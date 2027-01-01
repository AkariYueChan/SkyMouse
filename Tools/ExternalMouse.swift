import AppKit
import IOKit.hid

// Selection is restricted to separate external mouse interfaces. A paired keyboard
// or a built-in trackpad must never be opened as the pointer we lock.
struct ExternalMousePolicy {
    static func eligible(transport: String, internalDevice: Bool, mouse: Bool, other: Bool) -> Bool {
        let input = transport.lowercased()
        return mouse && !internalDevice && !other && (input == "usb" || input.hasPrefix("bluetooth"))
    }

    static func recent(buttonUp: Double, now: Double) -> Bool {
        recent(trigger: buttonUp, now: now)
    }

    static func recent(trigger: Double, now: Double) -> Bool {
        let age = now - trigger
        return age >= 0 && age < 0.18
    }
}

private let mouseInput: IOHIDValueCallback = { context, result, _, value in
    guard result == kIOReturnSuccess, let context else { return }
    let mouse = Unmanaged<ExternalMouse>.fromOpaque(context).takeUnretainedValue()
    mouse.receive(value)
}

// Called on the same main run loop as the display link. When a display
// callback already owes a frame, the next X/Y reports can be consumed by
// that frame directly. Never put wheel or button edges into this batch.
struct PointerBatch {
    private var x = 0.0, y = 0.0
    private(set) var scheduled = false
    mutating func append(x dx: Double, y dy: Double, waitingForDisplay: Bool) -> Bool {
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return false }
        x += dx
        y += dy
        guard !scheduled, !waitingForDisplay else { return false }
        scheduled = true
        return true
    }
    mutating func take(fromCallback: Bool) -> (Double, Double)? {
        if fromCallback { scheduled = false }
        guard x != 0 || y != 0 else { return nil }
        defer { x = 0; y = 0 }
        return (x, y)
    }
}

// All device calls, activation, input callbacks and teardown run on the main loop.
final class ExternalMouse {
    // A fullscreen animation can briefly take the game out of the
    // foreground. This token is only an identity, never an open device.
    struct Previous {
        fileprivate let device: IOHIDDevice
        let pid: pid_t
        let stamp: Double
    }
    func previous(pid: pid_t, at now: Double) -> Previous? {
        guard let device = active ?? pausedMouse else { return nil }
        return Previous(device: device, pid: pid, stamp: now)
    }
    func remember(_ previous: Previous, pid: pid_t, now: Double) -> Bool {
        guard previous.pid == pid, now >= previous.stamp, now - previous.stamp < 2,
              automatic, !listening, !isLocked, !canResume, Self.access else { return false }
        pausedMouse = previous.device
        return true
    }
    private var devices: [IOHIDDevice] = []
    private var active: IOHIDDevice?
    private var pausedMouse: IOHIDDevice?
    private var lastTrigger: (device: IOHIDDevice, time: Double)?
    private var pressed: UInt32?
    private var serial = 0
    private var batch = PointerBatch()
    private var enqueued = false
    private let mode = CFRunLoopMode.commonModes.rawValue
    var automatic = false {
        didSet {
            guard oldValue != automatic else { return }
            // Reconfigure passive matching and discard triggers from the other mode.
            if listening { stop(); start() }
            pressed = nil
        }
    }
    var movementDetected: (() -> Void)?
    var waitingForDisplay: (() -> Bool)?
    func pendingMovement() -> (Double, Double)? {
        guard active != nil else { return nil }
        return batch.take(fromCallback: false)
    }
    var moved: ((Double, Double) -> Void)?
    var button: ((UInt32, Bool) -> Void)?
    var wheel: ((Int) -> Void)?
    var finish: (() -> Void)?
    var isLocked: Bool { active != nil }
    var canResume: Bool { pausedMouse != nil }
    var listening: Bool { !devices.isEmpty }
    static var access: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    static func request() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    private static func eligible(_ device: IOHIDDevice) -> Bool {
        guard let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String else { return false }
        let builtIn = (IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? NSNumber)?.boolValue == true
        let mouse = IOHIDDeviceConformsTo(device, 1, 2)
        let other = IOHIDDeviceConformsTo(device, 1, 6) || IOHIDDeviceConformsTo(device, 1, 7)
            || IOHIDDeviceConformsTo(device, 13, 5) || IOHIDDeviceConformsTo(device, 13, 4)
        return ExternalMousePolicy.eligible(transport: transport, internalDevice: builtIn, mouse: mouse, other: other)
    }

    func start() {
        guard devices.isEmpty, active == nil, pausedMouse == nil, Self.access else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 2] as CFDictionary)
        guard let list = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return }
        for candidate in list where Self.eligible(candidate) {
            let service = IOHIDDeviceGetService(candidate)
            guard service != 0, let device = IOHIDDeviceCreate(kCFAllocatorDefault, service),
                  Self.eligible(device), open(device, exclusive: false) == kIOReturnSuccess else { continue }
            devices.append(device)
        }
    }

    private func open(_ device: IOHIDDevice, exclusive: Bool) -> IOReturn {
        let flags = exclusive ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice) : 0
        let status = IOHIDDeviceOpen(device, flags)
        guard status == kIOReturnSuccess else { return status }
        // Passive automatic matching uses motion only. Read buttons and wheel
        // from the selected mouse once it has been captured exclusively.
        let axes = [(1, 48), (1, 49)]
        var pairs = exclusive ? [(9, 1), (9, 2)] + axes : (automatic ? axes : [(9, 2)])
        if exclusive { pairs.append((1, 56)) }
        let matches = pairs.map { [kIOHIDElementUsagePageKey: $0.0, kIOHIDElementUsageKey: $0.1] }
        IOHIDDeviceSetInputValueMatchingMultiple(device, matches as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(device, mouseInput, context)
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            let mouse = Unmanaged<ExternalMouse>.fromOpaque(context).takeUnretainedValue()
            let generation = mouse.serial
            DispatchQueue.main.async { [weak mouse] in
                guard let mouse, mouse.serial == generation else { return }
                if mouse.isLocked { mouse.finish?() }
                mouse.stop()
            }
        }, context)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), mode)
        return status
    }

    private func close(_ device: IOHIDDevice, exclusive: Bool) {
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), mode)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceRegisterRemovalCallback(device, nil, nil)
        IOHIDDeviceClose(device, exclusive ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice) : 0)
    }

    // Never guess among receivers. The trigger is mode-specific and expires.
    func lock() -> String? {
        guard !automatic else { return "自动模式需要移动外接鼠标。" }
        return lockRecent(missing: "未匹配到外接鼠标的右键，继续使用普通转换。")
    }

    func lockMoving() -> String? {
        guard automatic else { return "手动模式需要单击外接鼠标右键。" }
        return lockRecent(missing: "请移动外接鼠标后重试。")
    }

    private func lockRecent(missing: String) -> String? {
        guard Self.access else { return "未获输入监控权限，继续使用普通转换。" }
        guard !devices.isEmpty else { return "未找到独立外接鼠标，继续使用普通转换。" }
        guard let last = lastTrigger, ExternalMousePolicy.recent(trigger: last.time, now: ProcessInfo.processInfo.systemUptime),
              devices.contains(where: { $0 === last.device }) else {
            return missing
        }
        let service = IOHIDDeviceGetService(last.device)
        guard service != 0, let device = IOHIDDeviceCreate(kCFAllocatorDefault, service),
              Self.eligible(device) else { return "该设备不适合独占，继续使用普通转换。" }
        stop()
        let status = open(device, exclusive: true)
        guard status == kIOReturnSuccess else {
            // stop() also removed the passive listeners. A transient busy
            // device should not leave us deaf for the next watchdog period.
            if automatic { start() }
            return String(format: "系统未允许锁定（%08X），使用普通转换。", status)
        }
        active = device
        return nil
    }

    // Close the device while the menu is open. Keep only a reference to that
    // exact interface so Escape cannot accidentally seize a different mouse.
    func pauseForMenu() {
        let captured = active
        stop()
        pausedMouse = captured
    }

    func resumeAfterMenu() -> Bool {
        guard Self.access, let previous = pausedMouse else { return false }
        let service = IOHIDDeviceGetService(previous)
        guard service != 0, let device = IOHIDDeviceCreate(kCFAllocatorDefault, service),
              Self.eligible(device) else { return false }
        // pauseForMenu already closed and unscheduled the old interface.
        // Preserve its identity until a retry succeeds or the bridge gives up.
        guard open(device, exclusive: true) == kIOReturnSuccess else { return false }
        pausedMouse = nil
        active = device
        return true
    }

    func stop() {
        serial &+= 1
        pausedMouse = nil
        let captured = active
        active = nil
        if let captured { close(captured, exclusive: true) }
        for device in devices { close(device, exclusive: false) }
        devices.removeAll()
        lastTrigger = nil
        pressed = nil
        batch = PointerBatch()
        enqueued = false
    }

    fileprivate func receive(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let device = IOHIDElementGetDevice(element)
        let page = IOHIDElementGetUsagePage(element), usage = IOHIDElementGetUsage(element)
        let n = IOHIDValueGetIntegerValue(value)
        if active == nil {
            guard devices.contains(where: { $0 === device }) else { return }
            if !automatic {
                if page == 9 && usage == 2 && n == 0 {
                    lastTrigger = (device, ProcessInfo.processInfo.systemUptime)
                }
                return
            }
            guard page == 1, (usage == 48 || usage == 49), n != 0,
                  IOHIDElementIsRelative(element) else { return }
            lastTrigger = (device, ProcessInfo.processInfo.systemUptime)
            guard !enqueued else { return }
            enqueued = true
            let generation = serial
            DispatchQueue.main.async { [weak self] in
                guard let self, self.serial == generation else { return }
                self.enqueued = false
                guard self.automatic, self.listening, !self.isLocked,
                      let last = self.lastTrigger,
                      ExternalMousePolicy.recent(trigger: last.time, now: ProcessInfo.processInfo.systemUptime)
                else { return }
                self.movementDetected?()
            }
            return
        }
        guard active === device else { return }
        let generation = serial
        if page == 1 && usage == 56 {
            guard n != 0, IOHIDElementIsRelative(element) else { return }
            // Raw HID wheel deltas are positive up and negative down.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.serial == generation, self.isLocked else { return }
                self.wheel?(n)
            }
            return
        }
        if page == 9 && (usage == 1 || usage == 2) {
            if automatic {
                // Keep down and up edges separate even for a very quick tap.
                // Leave 'pressed' clear so tracking continues during a hold.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.serial == generation, self.isLocked, self.automatic else { return }
                    self.button?(usage, n != 0)
                }
                return
            }
            if n != 0 { pressed = usage }
            else if pressed == usage {
                pressed = nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.serial == generation, self.isLocked else { return }
                    self.finish?()
                }
            }
            return
        }
        guard page == 1, (usage == 48 || usage == 49), n != 0, pressed == nil,
              IOHIDElementIsRelative(element) else { return }
        guard batch.append(x: usage == 48 ? Double(n) : 0, y: usage == 49 ? Double(n) : 0,
                           waitingForDisplay: waitingForDisplay?() == true) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.serial == generation, self.isLocked else { return }
            guard let (x,y) = self.batch.take(fromCallback: true) else { return }
            self.moved?(x,y)
        }
    }
}
