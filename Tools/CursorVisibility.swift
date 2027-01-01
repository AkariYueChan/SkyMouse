import AppKit

// All operations are serialized on the bridge's main run loop. SkyMouse never
// becomes the key app to hide a pointer, nor does it change the cursor image,
// system scale or another application's WindowServer connection.
struct PointerDriver {
    var background: (Bool) -> Bool
    var hide: () -> Bool
    var show: () -> Bool
    var visible: () -> Bool?

    static func system() -> PointerDriver {
        typealias Connection = @convention(c) () -> Int32
        typealias SetFlag = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        typealias Visible = @convention(c) () -> UInt32
        let process = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        let connection = dlsym(process, "CGSMainConnectionID").map { unsafeBitCast($0, to: Connection.self) }
        let set = dlsym(process, "CGSSetConnectionProperty").map { unsafeBitCast($0, to: SetFlag.self) }
        // Deprecated visibility data is advisory only. Never derive ownership
        // of another application's hide count from a visibility reading.
        let read = dlsym(process, "CGCursorIsVisible").map { unsafeBitCast($0, to: Visible.self) }
        return PointerDriver(background: { enabled in
            guard let connection, let set else { return false }
            let own = connection()
            guard own != 0 else { return false }
            let value: CFBoolean = enabled ? kCFBooleanTrue : kCFBooleanFalse
            return set(own, own, "SetsCursorInBackground" as CFString, value) == 0
        }, hide: {
            CGDisplayHideCursor(CGMainDisplayID()) == .success
        }, show: {
            CGDisplayShowCursor(CGMainDisplayID()) == .success
        }, visible: { read.map { $0() != 0 } })
    }
}

// A successful hide owns exactly one show. No increment per input, frame or
// diagnostic check. The background property exists only while our grab lasts.
final class CursorVisibility {
    static let key = "SkyMouse.HideWhileTurning"
    private let driver: PointerDriver
    private(set) var attempted = false
    private(set) var ownsHide = false
    private var configured = false

    init(driver: PointerDriver = .system()) { self.driver = driver }

    func conceal() {
        guard !attempted, !ownsHide else { return }
        attempted = true
        configured = driver.background(true)
        guard configured else { return }
        ownsHide = driver.hide()
        if !ownsHide { clearFlag() }
    }

    private func clearFlag() {
        if configured && driver.background(false) { configured = false }
    }

    func reveal() {
        attempted = false
        if ownsHide {
            guard driver.show() else { return }
            ownsHide = false
        }
        clearFlag()
    }

    var needsRecovery: Bool { !attempted && (ownsHide || configured) }
    var reportedVisible: Bool? { driver.visible() }

    // Don't display a clipped arrow then wait for HID teardown to relocate it.
    // Move while still hidden. Deliver zero-motion end markers at the same
    // destination so a late packet cannot put the arrow back on the edge.
    func openMenu(position: () -> CGPoint?, finish: (CGPoint?) -> Void, release: () -> Void)
        -> (request: Double, complete: Double) {
        let start = ProcessInfo.processInfo.systemUptime
        let point = position()
        reveal()
        let request = ProcessInfo.processInfo.systemUptime
        finish(point)
        release()
        return (request - start, ProcessInfo.processInfo.systemUptime - start)
    }

    func diagnostic() -> String {
        guard ownsHide else { return attempted ? "隐藏不可用，已改用边缘停放" : "未请求隐藏" }
        switch driver.visible() {
        case true: return "系统报告可见，使用边缘停放"
        case false: return "系统报告已隐藏"
        default: return "已请求隐藏，可见性未知"
        }
    }

    deinit { reveal() }
}
