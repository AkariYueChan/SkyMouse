import AppKit
import ApplicationServices
import QuartzCore

// The display link retains this proxy, not the bridge. Screen selection is
// based on the game anchor, including when the game is on another display.
private final class RefreshDriver: NSObject {
    var tick: (() -> Void)?
    private var link: CADisplayLink?
    var connected: Bool { link != nil }

    func attach(at anchor: CGPoint) {
        stop()
        var id = CGDirectDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(anchor, 1, &id, &count) == .success, count == 1,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
              }) else { return }
        let display = screen.displayLink(target: self, selector: #selector(onFrame(_:)))
        let maximum = Float(max(1, min(screen.maximumFramesPerSecond, 120)))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum),
                                                          maximum: maximum, preferred: maximum)
        display.isPaused = true
        display.add(to: .main, forMode: .common)
        link = display
    }
    @objc private func onFrame(_ sender: CADisplayLink) {
        if sender === link && !sender.isPaused { tick?() }
    }
    func wake() { if let link, link.isPaused { link.isPaused = false } }
    func pause() { if let link, !link.isPaused { link.isPaused = true } }
    func stop() { link?.invalidate(); link = nil }
    deinit { stop() }
}

enum CursorKey: String, Codable, CaseIterable {
    case option = "Option", command = "Command"
    var mask: CGEventFlags { self == .option ? .maskAlternate : .maskCommand }
    var symbol: String { self == .option ? "⌥" : "⌘" }
    func matches(_ code: Int64) -> Bool {
        self == .option ? code == 58 || code == 61 : code == 55 || code == 54
    }

    // Option is already reserved as the camera release key. A plain click
    // outside the game should not also ask macOS to hide the active app.
    func outsideClick(_ flags: CGEventFlags) -> CGEventFlags {
        guard self == .option, flags.contains(.maskAlternate),
              flags.intersection([.maskCommand, .maskControl, .maskShift]).isEmpty else { return flags }
        return flags.subtracting(.maskAlternate)
    }
}

struct AutoEntry {
    private(set) var attempted = false
    private var pending = false
    private var generation = 0
    private var process: pid_t?
    // A quick relaunch may never deliver an inactive watchdog tick.
    // Retain an emergency release only for this foreground game process.
    mutating func visit(_ pid: pid_t) {
        guard process != pid else { return }
        reset()
        process = pid
    }
    mutating func reset() {
        attempted = false
        pending = false
        process = nil
        generation &+= 1
    }
    mutating func schedule() -> Int? {
        guard !attempted, !pending else { return nil }
        pending = true
        return generation
    }
    mutating func ready(_ token: Int) -> Bool {
        guard token == generation, pending else { return false }
        pending = false
        return true
    }
    mutating func started() { attempted = true }
}

// A stream can deliver an early buffer before startCapture returns. Require
// two fresh gameplay readings *after* success. There is no timeout to lock.
struct EntryProof {
    let window: PlayWindow
    private var first: Double?
    private var latest = -Double.infinity
    init(_ window: PlayWindow) { self.window = window }

    func matches(_ w: PlayWindow) -> Bool {
        window.sameWindow(as: w) && window.rect == w.rect
    }
    mutating func observe(_ reading: PanelReading, stamp: Double, now: Double, started: Bool) {
        guard stamp.isFinite, now.isFinite, stamp > latest, now >= stamp else { return }
        let gap = stamp - latest
        latest = stamp
        guard started, now - stamp <= 0.095, reading.cue == .play, reading.returnCue == .play else {
            first = nil
            return
        }
        if first == nil || gap > 0.150 { first = stamp }
    }
    func ready(_ w: PlayWindow, now: Double, started: Bool) -> Bool {
        guard started, matches(w), let first, latest - first >= 0.010 else { return false }
        return now >= latest && now - latest <= 0.110
    }
}

// Recheck the live input state immediately before seizing a device: a text
// control check can span a click, a focus change, or a pointer crossing.
enum CameraReturn {
    case release, wait, resume
    static func decision(frontmost: Bool, inside: Bool, modifier: Bool, escape: Bool,
                         clicking: Bool, menu: Bool, editing: Bool, inspecting: Bool) -> CameraReturn {
        if !frontmost { return .release }
        if !inside || modifier || escape || clicking || menu || editing || inspecting { return .wait }
        return .resume
    }
}

// One scroll event carries both axes. The Quartz and NSEvent phase bit values differ.
struct ScrollOutput {
    let source = CGEventSource(stateID: .privateState)
    init() { source?.localEventsSuppressionInterval = 0 }
    func wheel(_ ticks: Int, pixels: Int, reverse: Bool, route: ZoomRoute, at point: CGPoint) -> CGEvent? {
        guard route.pixelBased, point.x.isFinite, point.y.isFinite,
              let delta = PixelWheel.pulse(ticks, pixels: pixels, reverse: reverse),
              let e = event(delta, at: point, independent: true) else { return nil }
        // The original variant reproduces the packet that zoomed when
        // the independent camera option was enabled. In the default path
        // declare a complete single scroll to avoid a second smoothing pass.
        if route == .pixel { e.setIntegerValueField(.scrollWheelEventScrollCount, value: 1) }
        return e
    }
    func event(_ pulse: Pulse, at point: CGPoint, independent: Bool = false) -> CGEvent? {
        if independent && (pulse.phase == .ended || (pulse.x == 0 && pulse.y == 0)) { return nil }
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: pulse.y, wheel2: pulse.x, wheel3: 0) else { return nil }
        e.location = point
        e.flags = []
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: independent ? 0 : Int64(pulse.phase.rawValue))
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        return e
    }
}

// Observe actual position without injecting clicks, drags or mouseMoved
// events into PlayCover's virtual touch handling.
enum PointerCheck {
    static func location(_ current: CGPoint, in w: PlayWindow, goal: CGPoint) -> String {
        guard w.rect.contains(current) else { return "窗口外" }
        if w.usesRightEdge, abs(current.x - w.anchor.x) + abs(current.y - w.anchor.y) <= 3 {
            return "全屏右下侧"
        }
        if abs(current.x - goal.x) + abs(current.y - goal.y) <= 3 {
            return goal.y < w.rect.minY + 32 ? "标题栏" : "下边缘"
        }
        if abs(current.x - w.anchor.x) + abs(current.y - w.anchor.y) <= 3 {
            return "手势位置（" + (w.placement == .automatic ? "左边缘" : w.placement.rawValue) + "）"
        }
        if abs(current.x - w.rect.midX) <= w.rect.width * 0.21,
           abs(current.y - w.rect.midY) <= w.rect.height * 0.25 { return "游戏中央" }
        return "其他位置"
    }
}

enum GesturePlacement: String, CaseIterable {
    case automatic = "自动避让", left = "左边缘", lower = "下边缘", original = "原位置"
    static let key = "SkyMouse.GesturePlacement"

    func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .automatic, .left:
            return CGPoint(x: rect.minX + 12, y: rect.midY)
        case .lower:
            return CGPoint(x: rect.midX, y: rect.maxY - 16)
        case .original:
            return CGPoint(x: rect.minX + 0.58 * rect.width, y: rect.minY + 0.52 * rect.height)
        }
    }
}

struct PlayWindow {
    static let id = "com.netease.sky"
    let pid: pid_t
    let number: Int
    let rect: CGRect
    // Only store the identity, never a cached "frontmost" decision.
    // Copies made while checking window geometry retain the same identity.
    private(set) var application: NSRunningApplication? = nil
    private(set) var placement: GesturePlacement = .left
    // Use the same point when checking ownership and when sending every
    // turn, pinch, wheel and end packet. A moved physical cursor alone does
    // not override the location carried in a Quartz scroll event.
    private(set) var usesRightEdge = false
    var anchor: CGPoint { usesRightEdge ? FullScreenEdge.point(in: rect) : placement.point(in: rect) }

    // Keep the public hit test for real clicks and free movement unchanged.
    // Only a previously confirmed full-screen gesture can use the final column.
    var ownsAnchor: Bool { usesRightEdge ? ownsSurface(anchor) : owns(anchor) }
    var safeAnchor: Bool {
        if !usesRightEdge { return Self.safeToPlace(anchor) }
        var display = CGDirectDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(anchor, 1, &display, &count) == .success, count == 1 else { return false }
        return FullScreenEdge.geometryFits(rect: rect, screen: CGDisplayBounds(display))
    }

    func selectingEdge(fullScreen: () -> Bool, unobstructed: (CGPoint) -> Bool) -> PlayWindow {
        var result = self
        result.usesRightEdge = placement == .automatic && fullScreen() && unobstructed(FullScreenEdge.point(in: rect))
        return result
    }

    // Only called on the main loop at entry or after a stable window change.
    func resolved() -> PlayWindow {
        selectingEdge(fullScreen: { stillFront && FullScreenEdge.confirmed(pid: pid, rect: rect) },
                      unobstructed: { stillFront && ownsSurface($0) })
    }

    // A gesture end is a zero-delta event. Only its final return to a menu
    // may use a free cursor location, never a real movement or zoom packet.
    func endPoint(_ location: CGPoint?, owned: (CGPoint) -> Bool) -> CGPoint {
        guard let location, inContent(location), owned(location) else { return anchor }
        return location
    }

    func menuPoint(origin: CGPoint?, usable: (CGPoint) -> Bool) -> CGPoint? {
        if let origin, inContent(origin), usable(origin) { return origin }
        // The old origin may be on the right edge, behind an overlay, or
        // outside a resized window. Restore well inside the game in that case.
        for fraction: CGFloat in [0.50, 0.35, 0.22] {
            let point = CGPoint(x: rect.minX + rect.width * fraction, y: rect.midY)
            if usable(point) { return point }
        }
        return nil
    }

    func parkedForResize(current: CGPoint?, resting: CGPoint?, modifier: Bool) -> CGPoint? {
        guard !modifier, let current, let resting else { return nil }
        for p in [resting, anchor] where abs(current.x - p.x) + abs(current.y - p.y) <= 1 {
            return current
        }
        return nil
    }

    func placing(_ requested: GesturePlacement, usable: (CGPoint) -> Bool) -> PlayWindow {
        var result = self
        result.usesRightEdge = false
        let alternate: GesturePlacement = requested == .lower ? .left : .lower
        result.placement = usable(requested.point(in: rect)) ? requested : alternate
        return result
    }

    // Scrolling is delivered to anchor. The physical pointer has a different
    // job. Prefer the game's own title strip, never another app or a hot corner.
    func cursorCandidates(on screen: CGRect, exclusive: Bool) -> [CGPoint] {
        var choices: [CGPoint] = []
        if exclusive, rect.minY > screen.minY + 20 {
            // Allow for a 38 pt menu bar above the title strip.
            let y = max(rect.minY + 13, screen.minY + 57)
            if y <= rect.minY + 23 {
                for x in [0.27, 0.41] {
                    choices.append(CGPoint(x: rect.minX + max(105, x * rect.width), y: y))
                }
            }
        }
        // The physical cursor never parks on the left joystick or in a hot
        // corner. Leave room for the Dock when the window spans the screen.
        let y = min(rect.maxY - (exclusive ? 8 : 16), screen.maxY - 16)
        choices.append(CGPoint(x: rect.midX, y: y))
        choices.append(CGPoint(x: rect.midX, y: min(rect.maxY - 32, y - 12)))
        return choices.filter {
            $0.x <= rect.midX && Self.safe($0, in: screen) && rect.contains($0) && (exclusive || inContent($0))
        }
    }
    func cursorPoint(exclusive: Bool) -> CGPoint? {
        var display = CGDirectDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(anchor, 1, &display, &count) == .success, count == 1 else { return nil }
        if exclusive && usesRightEdge && safeAnchor && ownsSurface(anchor) { return anchor }
        return cursorCandidates(on: CGDisplayBounds(display), exclusive: exclusive).first(where: ownsSurface)
    }

    // Only constrain automatic re-entry. A free pointer is never clipped.
    func inContent(_ point: CGPoint) -> Bool {
        rect.insetBy(dx: 6, dy: 6).contains(point) && point.y > rect.minY + 32
    }

    static func safe(_ point: CGPoint, in display: CGRect) -> Bool {
        display.insetBy(dx: 12, dy: 12).contains(point) &&
            point.x <= display.maxX - 140 && point.y >= display.minY + 56
    }

    static func safeToPlace(_ point: CGPoint) -> Bool {
        var screen = CGDirectDisplayID(), count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &screen, &count) == .success, count == 1 else { return false }
        return safe(point, in: CGDisplayBounds(screen))
    }

    static func foreground() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == id,
              app.isActive, !app.isHidden, !app.isTerminated else { return nil }
        return app
    }

    // Fetching processIdentifier on a fresh object can synchronously request
    // dynamic properties. AppKit recommends comparing the running applications.
    var stillFront: Bool {
        guard let application, let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front === application || front.isEqual(application)
    }

    // Locating the window only requires geometry and ownership.
    static func find(placement: GesturePlacement, preparing: Bool = false) -> PlayWindow? {
        guard let app = foreground(),
              let w = visible(pid: app.processIdentifier, application: app)?.placing(placement, usable: safeToPlace)
        else { return nil }
        return preparing ? w : w.resolved()
    }

    // A Space transition may replace the window or keep its old number
    // alive off-screen. Only search the original process's visible windows.
    func visibleReplacement(placement: GesturePlacement) -> PlayWindow? {
        Self.visible(pid: pid, application: application)?.placing(placement, usable: Self.safeToPlace)
    }

    private static func visible(pid: pid_t, application: NSRunningApplication?) -> PlayWindow? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] else { return nil }
        var selected = select(pid: pid, windows: windows)
        selected?.application = application
        return selected
    }

    static func select(pid: pid_t, windows: [[String: Any]]) -> PlayWindow? {
        // A non-interactive 66 × 20 title bar indicator can precede the actual game.
        for w in windows {
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid,
                  (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue != false,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  w[kCGWindowLayer as String] as? Int == 0,
                  let number = w[kCGWindowNumber as String] as? Int, number > 0,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.width.isFinite, rect.size.height.isFinite,
                  rect.size.width >= 380, rect.size.height >= 240
            else { continue }
            return PlayWindow(pid: pid, number: number, rect: rect)
        }
        return nil
    }

    func owns(_ point: CGPoint) -> Bool {
        inContent(point) && ownsSurface(point)
    }
    func ownsSurface(_ point: CGPoint) -> Bool {
        guard rect.contains(point) else { return false }
        let cocoaPoint = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        return NSWindow.windowNumber(at: cocoaPoint, belowWindowWithWindowNumber: 0) == number
    }

    func sameWindow(as other: PlayWindow) -> Bool {
        pid == other.pid && number == other.number
    }

    // Recheck only the current game window. Never follow a second window
    // or a new process just because the original one moved or disappeared.
    func refreshed() -> PlayWindow? {
        guard let id = CGWindowID(exactly: number),
              let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              var live = Self.select(pid: pid, windows: info), sameWindow(as: live) else { return nil }
        live.application = application
        live.placement = placement
        live.usesRightEdge = usesRightEdge && live.rect == rect
        return live
    }

    func isCurrent() -> Bool {
        refreshed()?.rect == rect && ownsAnchor
    }
}

// Only two matching observations, separated by a display interval, can
// promote an on-screen window. A stale result, drag or failed hit test
// restarts the pair. Never treat a missing window as an explicit exit.
struct WindowTransition {
    let original: PlayWindow
    let started: Double
    private var candidate: PlayWindow?
    private var first = 0.0
    private(set) var probes = 0

    init(from original: PlayWindow, at now: Double) {
        self.original = original
        started = now
    }

    mutating func sample(_ window: PlayWindow?, at now: Double, usable: Bool) -> Bool {
        probes += 1
        guard usable, let window, window.pid == original.pid, now.isFinite, now >= started else {
            candidate = nil
            return false
        }
        if let prior = candidate, prior.sameWindow(as: window), prior.rect == window.rect,
           now >= first, now - first < 0.15 {
            return now - first >= 0.016
        }
        candidate = window
        first = now
        return false
    }

    func interval(at now: Double) -> Double {
        if candidate != nil || now - started < 1.2 { return 0.017 }
        return now - started < 5 ? 0.08 : 0.25
    }
}

// A closed window can be replaced while the app remains frontmost. Observe
// only geometry hints; the authoritative bounds still come from WindowServer.
private final class GameWindowObserver {
    private var observer: AXObserver?
    var changed: (() -> Void)?
    func start(_ pid: pid_t) {
        stop()
        var result: AXObserver?
        guard AXObserverCreate(pid, { _, _, _, ref in
            guard let ref else { return }
            Unmanaged<GameWindowObserver>.fromOpaque(ref).takeUnretainedValue().changed?()
        }, &result) == .success, let result else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.012)
        for name in [kAXWindowResizedNotification, kAXWindowMovedNotification,
                     kAXWindowCreatedNotification, kAXMainWindowChangedNotification] {
            let status = AXObserverAddNotification(result, app, name as CFString,
                                                   Unmanaged.passUnretained(self).toOpaque())
            if status == .cannotComplete { break }
        }
        observer = result
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(result), .commonModes)
    }
    func stop() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
    }
    deinit { stop() }
}

private let handleMouse: CGEventTapCallBack = { _, type, event, reference in
    guard let reference else { return Unmanaged.passUnretained(event) }
    let bridge = Unmanaged<Bridge>.fromOpaque(reference).takeUnretainedValue()
    return bridge.filter(type, event) ? nil : Unmanaged.passUnretained(event)
}

// All state runs on the main run loop. No key-down or key-up events are registered.
final class Bridge: ObservableObject {
    enum State: String {
        case permission = "等待授权", paused = "已暂停", waiting = "等待游戏置前"
        case ready = "光标模式", locked = "视角模式", failed = "暂时不可用", preview = "正在试转"
        case menu = "临时光标"
        case preparing = "等待游戏画面"
    }
    @Published private(set) var state = State.waiting
    @Published private(set) var note = ""
    @Published var enabled = true { didSet { sync() } }
    @Published var gain: Double = 1.0 { didSet { motion.gain = gain } }
    @Published var invertX = false { didSet { motion.invertX = invertX } }
    @Published var invertY = false { didSet { motion.invertY = invertY } }
    @Published var response = CameraResponse.synced
    @Published var gesturePlacement = GesturePlacement(rawValue: UserDefaults.standard.string(forKey: GesturePlacement.key) ?? "") ?? .automatic {
        didSet {
            guard running, gesturePlacement != oldValue else { return }
            UserDefaults.standard.set(gesturePlacement.rawValue, forKey: GesturePlacement.key)
            resetControls()
        }
    }
    @Published var hideWhileTurning = (UserDefaults.standard.object(forKey: CursorVisibility.key) as? Bool) ?? true {
        didSet {
            guard running, oldValue != hideWhileTurning else { return }
            UserDefaults.standard.set(hideWhileTurning, forKey: CursorVisibility.key)
            if !hideWhileTurning { visibility.reveal() }
            else if let w = target { concealIfLocked(in: w) }
        }
    }
    @Published var wheelPixels = PixelWheel.standard
    @Published var reverseWheel = false
    @Published var zoomRoute = ZoomRoute.pixel
    @Published var reduceLoad = true {
        didSet {
            guard oldValue != reduceLoad else { return }
            frames.setReducedLoad(reduceLoad, now: ProcessInfo.processInfo.systemUptime)
        }
    }
    @Published var rightClick = false { didSet { if running && oldValue != rightClick { resetControls() } } }
    @Published var cursorKey = CursorKey.option { didSet { if running && oldValue != cursorKey { resetControls() } } }
    @Published var lockExternal = false { didSet { if running { sync() } } }
    @Published var returnMode = ReturnMode.visual {
        didSet {
            if running && returnMode != oldValue {
                let hadTarget = target != nil
                release(restore: false)
                if hadTarget { autoEntry.reset() }
                sync()
            }
        }
    }
    @Published private(set) var access = SetupAccess(trusted: false, posting: false, input: false, screen: false)
    private var canInspect: Bool { access.ready && returnMode == .visual }
    @Published private(set) var interactionResult = ""
    @Published private(set) var returnResult = ""
    @Published private(set) var lastReturn = ""
    @Published private(set) var lastPopup = ""
    private var canReadMouse: Bool { access.ready && lockExternal }
    @Published private(set) var lockStatus = ""
    @Published private(set) var total = 0
    @Published private(set) var lastTiming = ""
    @Published private(set) var lastZoom = ""
    @Published private(set) var zoomDetail = ""
    @Published private(set) var lastCapture = ""
    @Published private(set) var lastGestures = ""
    @Published private(set) var windowDetail = ""
    @Published private(set) var cursorDetail = ""
    @Published private(set) var inputPositionDetail = ""
    @Published var presentationDetail = ""
    var onChange: (() -> Void)?
    var settingsVisible: () -> Bool = { true }
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var target: PlayWindow?
    private var mouseOrigin: CGPoint?
    private var restingPoint: CGPoint?
    private var pointerTicket: UInt64 = 0
    private var observedTurn = false
    private var observedZoom = false
    private let visibility = CursorVisibility()
    @Published private(set) var visibilityDetail = ""
    @Published private(set) var revealDetail = ""
    private var motion = Motion()
    private var gestureSummary = GestureSummary()
    private let external = ExternalMouse()
    private var buttonKeys = ButtonKeys()
    private var wheelZoom = Zoom()
    private var classicZoom = ClassicZoom()
    private var previewWheel = PreviewWheel()
    private var quietTurns = 0, suppressedMotion = 0, intentionalReturns = 0
    private var pinchGrace = PinchGrace()
    private var activeRoute = ZoomRoute.classic
    private var zoomPreview: ZoomPreview?
    private var previewSteps = 0
    private var channel = GestureChannel()
    private var zoomPacing = ZoomPacing()
    private var pixelDuringTurn = 0
    private var gestureTarget = GestureTarget()
    private var menuKeys = MenuKeys()
    private var zFadeUntil = -Double.infinity
    private var editor = ChatEditor()
    private var editorSchedule = EditorSchedule()
    private var editorProbePending = false
    private var resumeAt: Double?
    private var nextWindowRefresh = 0.0
    private var refreshingWindow = false
    private let windowObserver = GameWindowObserver()
    private var transition: WindowTransition?
    private var deferredInspection: ReturnPolicy.Reason?
    private var previousMouse: ExternalMouse.Previous?
    private var parkedBeforeResize: CGPoint?
    private var rapidChecksUntil = 0.0
    private var recoveredWindows = 0
    private var recoveredDevices = 0
    private var awaitingDevice = false
    private var lastTransitionTime = 0
    private var shortcuts = ShortcutFilter()
    private var optionHeld = false
    private var optionClick = false
    private var autoEntry = AutoEntry()
    private var nextLockAttempt = 0.0
    private var inspectionID = 0
    private var frames = GameFrame()
    private var proof: EntryProof?
    private var menuClick = MenuClick()
    private var manualPrimed: pid_t?
    private var panels = LivePanels()
    private var noEditorAt: Double?
    private var verifyFriendExit = false
    private var inspectionReason: ReturnPolicy.Reason?
    private var inspecting: Bool { inspectionReason != nil }
    private var motionCheckAt = 0.0
    private var nextPanelCheck = 0.0
    private var recoveryTap = RecoveryTap()
    private var resumeStart: Double?
    private var lockRetries = 0
    private var sessionID = 0
    private var nextProbe = 0.0
    private var delivery = Delivery()
    private var cadence = MotionCadence()
    private var timing = SendTimes()
    private var activity: NSObjectProtocol?
    private var isImmediate = false
    private var synchronizedTurns = false
    private let refreshDriver = RefreshDriver()
    private var refreshGate = RefreshGate()
    private var paced: Bool { reduceLoad && external.isLocked && previewUntil == nil }
    private var lastCursorCheck = 0.0
    private var lastSafetyCheck = 0.0
    private let output = ScrollOutput()
    private var swallowRight = false
    private var swallowLeft = false
    private var scheduler: DispatchSourceTimer?
    private var watchdog: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastCheck: Double = 0
    private var lastWheelCheck = -Double.infinity
    private var previewUntil: Double?
    private var count = 0
    private var blocked = false
    @Published private var previewPending = false
    private var running = false
    private func currentAccess() -> SetupAccess {
        SetupAccess(trusted: AXIsProcessTrusted(), posting: CGPreflightPostEventAccess(),
                    input: ExternalMouse.access, screen: CGPreflightScreenCaptureAccess())
    }
    var canPreview: Bool {
        // The watchdog owns privacy checks. Do not repeat them for each
        // button on every SwiftUI update. tryPreview calls sync() again.
        access.ready && enabled && !previewPending && target == nil && (state == .waiting || state == .ready)
    }

    func start() {
        guard !running else { return }
        running = true
        windowObserver.changed = { [weak self] in self?.checkWindowSoon() }
        refreshDriver.tick = { [weak self] in self?.displayFrame() }
        motion.gain = gain
        motion.invertX = invertX
        motion.invertY = invertY
        external.automatic = !rightClick
        external.waitingForDisplay = { [weak self] in
            guard let self else { return false }
            return self.synchronizedTurns && self.refreshGate.waiting
        }
        external.movementDetected = { [weak self] in
            guard let self, !self.rightClick, self.lockExternal, self.state == .locked,
                  !self.optionHeld, !self.editor.active, !self.menuKeys.menuOpen,
                  let w = self.target, !self.external.isLocked, !self.external.canResume,
                  PlayWindow.foreground()?.processIdentifier == w.pid else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= self.nextLockAttempt, w.ownsAnchor,
                  !CGEventSource.buttonState(.combinedSessionState, button: .left),
                  !CGEventSource.buttonState(.combinedSessionState, button: .right) else { return }
            self.nextLockAttempt = now + 0.10
            if let error = self.external.lockMoving() { self.lockStatus = error }
            else { self.parkMouse(in: w) }
        }
        external.moved = { [weak self] dx, dy in
            guard let self, let w = self.target, self.external.isLocked else { return }
            if !self.visibility.attempted { self.concealIfLocked(in: w) }
            self.move(dx, dy, in: w)
        }
        external.button = { [weak self] usage, down in
            self?.mouseButton(usage, down: down)
        }
        external.wheel = { [weak self] ticks in self?.zoom(ticks) }
        external.finish = { [weak self] in self?.release(restore: true) }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self else { return }
                if let w = self.target {
                    let front = PlayWindow.foreground()?.processIdentifier == w.pid
                    if notification.name == NSWorkspace.activeSpaceDidChangeNotification && front {
                        self.suspendForWindow(w)
                    } else if !front || notification.name != NSWorkspace.didActivateApplicationNotification {
                        self.release(restore: false, rememberMouse: !front &&
                            (notification.name == NSWorkspace.activeSpaceDidChangeNotification ||
                             notification.name == NSWorkspace.didActivateApplicationNotification))
                    } else {
                        self.checkWindowSoon()
                    }
                }
                self.sync()
            })
        }
        let timer = Timer(timeInterval: 0.65, repeats: true) { [weak self] _ in
            guard let self else { return }
            // When parked in the menu bar, avoid polling four permission APIs.
            // Workspace activation still wakes the bridge immediately.
            if self.visibility.needsRecovery { self.visibility.reveal() }
            if self.target != nil || self.proof != nil || self.tap != nil || self.settingsVisible() ||
                PlayWindow.foreground() != nil { self.sync() }
        }
        watchdog = timer
        RunLoop.main.add(timer, forMode: .common)
        sync()
    }

    func stop() {
        running = false
        previousMouse = nil
        previewPending = false
        release(restore: false)
        removeTap()
        watchdog?.invalidate()
        watchdog = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
    }

    func retry() {
        blocked = false
        if !note.isEmpty { note = "" }
        sync()
    }

    // Opening this window never prompts. Only the button for the selected
    // service may issue a system request. Approval stays with the user.
    @discardableResult func request(_ service: SetupPermission) -> Bool {
        guard running, !currentAccess().granted(service) else { sync(); return true }
        switch service {
        case .accessibility:
            if !AXIsProcessTrusted() {
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            } else {
                _ = CGRequestPostEventAccess()
            }
        case .input: ExternalMouse.request()
        case .screen: _ = CGRequestScreenCaptureAccess()
        }
        retry()
        if access.granted(service) { return true }
        return service.settingsURLs(on: .current).contains { NSWorkspace.shared.open($0) }
    }

    private func resetControls() {
        previousMouse = nil
        release(restore: false)
        external.stop()
        external.automatic = !rightClick
        nextProbe = 0
        lockStatus = ""
        autoEntry.reset()
        sync()
    }

    // Only start once per visit. Emergency release stays effective until focus changes.
    private func scheduleAutomaticEntry(retry: Int = 0) {
        guard !rightClick, !previewPending, let token = autoEntry.schedule() else { return }
        let delay = retry == 0 ? 0.075 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.autoEntry.ready(token), self.running, self.enabled, !self.rightClick,
                  self.state == .ready, self.target == nil, self.access.ready, !self.previewPending else { return }
            guard CGEventSource.flagsState(.combinedSessionState).intersection([.maskAlternate, .maskCommand, .maskControl]).isEmpty,
                  !CGEventSource.keyState(.combinedSessionState, key: 53),
                  !CGEventSource.buttonState(.combinedSessionState, button: .left),
                  !CGEventSource.buttonState(.combinedSessionState, button: .right),
                  let w = PlayWindow.find(placement: self.gesturePlacement), w.ownsAnchor, let origin = CGEvent(source: nil)?.location,
                  self.begin(w, from: origin, preview: false) else {
                if retry < 12 { self.scheduleAutomaticEntry(retry: retry + 1) }
                return
            }
            self.autoEntry.started()
            let now = ProcessInfo.processInfo.systemUptime
            if let previous = self.previousMouse, self.lockExternal, self.canReadMouse,
               self.external.remember(previous, pid: w.pid, now: now) {
                self.awaitingDevice = true
                if self.state == .locked {
                    self.showPointer(w, restoreOrigin: false)
                    self.resumeAt = now
                    self.resumeStart = now
                }
            } else if self.state == .locked {
                self.listenForMouse()
            }
            self.previousMouse = nil
            if !self.editor.active, self.returnMode == .visual && self.canInspect, !self.awaitingDevice {
                self.inspect(w, reason: .activation)
            }
        }
    }

    private func listenForMouse() {
        guard lockExternal, canReadMouse, !rightClick, !external.isLocked, !external.canResume,
              !external.listening else { return }
        nextLockAttempt = 0
        external.start()
        nextProbe = ProcessInfo.processInfo.systemUptime + 0.25
    }

    private func update(_ newValue: State) {
        guard state != newValue else { return }
        state = newValue
        onChange?()
    }

    private func sync() {
        guard running else { return }
        if previewUntil == nil { publishZoom() }
        let checked = currentAccess()
        if checked != access {
            access = checked
            onChange?()
        }
        guard checked.ready else {
            previousMouse = nil
            previewPending = false
            blocked = false
            autoEntry.reset()
            release(restore: false)
            if tap != nil || external.listening || external.isLocked || external.canResume { removeTap() }
            update(.permission)
            return
        }
        let readMouse = canReadMouse
        if !readMouse || !enabled { previousMouse = nil }
        if !readMouse && (external.isLocked || external.listening || external.canResume) {
            release(restore: false)
            external.stop()
        }
        var inactive: State?
        if !enabled { inactive = .paused }
        else if blocked { inactive = .failed }
        else if let active = PlayWindow.foreground() {
            if manualPrimed != active.processIdentifier { manualPrimed = nil }
            if let w = target, w.pid != active.processIdentifier { release(restore: false) }
            autoEntry.visit(active.processIdentifier)
        } else { inactive = .waiting }
        if let inactive {
            autoEntry.reset()
            if inactive != .waiting { previewPending = false }
            release(restore: false, rememberMouse: inactive == .waiting)
            removeTap()
            update(inactive)
            return
        }
        // The first ScreenCaptureKit request may open a second system sheet
        // despite a positive preflight. Do not take any input until it returns.
        if target == nil, canInspect, !autoEntry.attempted, manualPrimed == nil {
            guard prepareForGame() else {
                if tap != nil || external.listening { removeTap() }
                update(.preparing)
                return
            }
            if rightClick && !previewPending {
                // Explicit right-click mode never keeps a stream while idle.
                manualPrimed = proof?.window.pid
                stopPreparing()
            }
        }
        if tap == nil && !installTap() {
            stopPreparing()
            note = "未能接管鼠标。请检查「\(PrivacySystem.current.controlTitle)」和「输入监控」，再重新打开 SkyMouse。"
            blocked = true
            update(.failed)
            return
        }
        if let tap, !CGEvent.tapIsEnabled(tap: tap) {
            release(restore: false, rememberMouse: true)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        if target == nil {
            update(.ready)
            scheduleAutomaticEntry()
        } else if let w = target, transition == nil, previewUntil == nil, canInspect, returnMode == .visual,
                  frames.shouldRetry(at: ProcessInfo.processInfo.systemUptime), w.isCurrent() {
            watchMenu(in: w)
        }
        if (rightClick && target == nil) || (!rightClick && state == .locked && !external.isLocked) {
            let now = ProcessInfo.processInfo.systemUptime
            if readMouse && !external.listening && now >= nextProbe {
                nextProbe = now + 2
                external.start()
            }
        }
    }

    private func installTap() -> Bool {
        let types: [CGEventType] = [.flagsChanged, .mouseMoved, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: handleMouse,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let src = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        tap = port
        tapSource = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    private func removeTap() {
        external.stop()
        nextProbe = 0
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        tapSource = nil
        swallowLeft = false
        swallowRight = false
    }

    fileprivate func filter(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            release(restore: false, rememberMouse: type == .tapDisabledByTimeout)
            swallowLeft = false
            swallowRight = false
            if type == .tapDisabledByTimeout, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }

        if state == .menu, type == .mouseMoved || type == .leftMouseDown || type == .rightMouseDown || type == .leftMouseDragged {
            parkedBeforeResize = nil
        }
        if state == .menu, type == .leftMouseUp { checkWindowSoon() }
        if type == .flagsChanged {
            gestureTarget.invalidate()
            guard let w = target, previewUntil == nil, PlayWindow.foreground()?.processIdentifier == w.pid else { return false }
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            guard cursorKey.matches(key) else { return false }
            let down = event.flags.contains(cursorKey.mask)
            if !optionHeld {
                let others: CGEventFlags = cursorKey == .option ? [.maskCommand, .maskControl] : [.maskAlternate, .maskControl]
                guard down, event.flags.intersection(others).isEmpty else { return false }
            }
            // Reserve Option to avoid toggling PlayCover. Pass Command to macOS.
            let wasHeld = optionHeld
            optionHeld = down
            if down {
                parkedBeforeResize = nil
                // Use the same position-before-show sequence as a menu. Do the
                // HID close outside the event tap, without waiting for a poll.
                if !wasHeld, state == .locked {
                    let session = sessionID
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.sessionID == session, self.optionHeld,
                              self.state == .locked, self.transition == nil,
                              let current = self.target, current.stillFront else { return }
                        self.showPointer(current)
                    }
                }
            } else { checkWindowSoon() }
            if wasHeld != down, state == .menu, menuKeys.menuOpen, !editor.active, !menuKeys.chatting {
                let now = ProcessInfo.processInfo.systemUptime
                if recoveryTap.change(down: down, now: now) {
                    cancelInspection()
                    menuKeys.reset()
                    shortcuts.protectHeld()
                    optionClick = false
                    returnResult = "双击 · 手动恢复"
                    resumeStart = now
                    resumeAt = now
                } else if !down && returnMode == .visual && canInspect {
                    inspect(w, reason: .modifier)
                }
            }
            return cursorKey == .option
        }
        if optionHeld, let w = target {
            // Let macOS route movement and drags across windows and displays,
            // including the interval before the next keyboard sample.
            if type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged { return false }
            if (type == .leftMouseDown || type == .leftMouseUp),
               PlayWindow.foreground()?.processIdentifier == w.pid, !w.owns(event.location) {
                event.flags = cursorKey.outsideClick(event.flags)
                return false
            }
        }
        if !rightClick && (type == .rightMouseDown || type == .rightMouseUp || type == .rightMouseDragged) {
            return false
        }
        if type == .mouseMoved || type == .rightMouseDragged {
            if state == .menu {
                if type == .mouseMoved, !inspecting, !optionHeld, menuKeys.menuOpen, !editor.active,
                   returnMode == .visual, canInspect, let w = target {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now >= motionCheckAt && (panels.active == nil || !panels.recent(now)) &&
                        w.rect.contains(event.location) &&
                        !CGEventSource.keyState(.combinedSessionState, key: 53) {
                        motionCheckAt = now + 0.5
                        inspect(w, reason: .motion)
                    }
                }
                return false
            }
            guard enabled, let w = target else { return type == .rightMouseDragged && swallowRight }
            if previewUntil != nil { return true }
            // While the selected mouse supplies HID deltas, do not capture the trackpad.
            if external.isLocked {
                gestureTarget.invalidate()
                // The grabbed mouse does not produce these events. Restore the
                // pointer on actual trackpad/second-device motion, not a warp.
                if visibility.attempted && (event.getIntegerValueField(.mouseEventDeltaX) != 0 ||
                                            event.getIntegerValueField(.mouseEventDeltaY) != 0) {
                    visibility.reveal()
                }
                return false
            }
            let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
            let dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            move(dx, dy, in: w)
            return target != nil
        }
        guard enabled, PlayWindow.foreground() != nil else {
            release(restore: false, rememberMouse: enabled)
            return false
        }
        switch type {
        case .rightMouseDown:
            if state == .menu {
                guard !optionHeld, !editor.active, !menuKeys.chatting,
                      let w = target, w.owns(event.location) else { return false }
                swallowRight = true
                return true
            }
            if target != nil {
                release(restore: true)
            } else {
                guard event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
                      !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return false }
                previewPending = false
                guard let w = PlayWindow.find(placement: gesturePlacement) else {
                    note = "找不到游戏主窗口。请展开窗口，宽度至少 380 点，高度至少 240 点。"
                    return false
                }
                guard w.owns(event.location) else { return false }
                guard w.ownsAnchor else {
                    note = "游戏画面被遮挡。移开浮窗后再试。"
                    return false
                }
                guard begin(w, from: event.location, preview: false) else {
                    note = "未能定位光标。请检查权限，并保持游戏在前台。"
                    return false
                }
            }
            swallowRight = true
            return true
        case .rightMouseUp:
            defer { swallowRight = false }
            if swallowRight && state == .menu && !editor.active && !menuKeys.chatting {
                cancelInspection()
                optionClick = false
                menuKeys.reset()
                resumeAt = ProcessInfo.processInfo.systemUptime + 0.04
                return true
            }
            if swallowRight, target != nil, lockExternal, previewUntil == nil {
                let current = sessionID
                // Let the matching physical button-up reach the HID callback first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.014) { [weak self] in
                    guard let self, self.sessionID == current, self.lockExternal, self.state == .locked,
                          !self.optionHeld, !self.editor.active, !self.menuKeys.menuOpen,
                          let w = self.target, PlayWindow.foreground()?.processIdentifier == w.pid,
                          w.ownsAnchor, !self.external.isLocked else { return }
                    if let error = self.external.lock() {
                        self.lockStatus = error
                        return
                    }
                    self.parkMouse(in: w)
                }
            }
            return swallowRight
        case .leftMouseDown:
            recoveryTap.reset()
            if let w = target, previewUntil == nil, w.owns(event.location) {
                let now = ProcessInfo.processInfo.systemUptime
                if state == .menu && canInspect && !editor.active && !menuKeys.chatting &&
                    !menuKeys.actionsOpen && !menuKeys.zHeld {
                    menuClick.down(inMenu: menuKeys.menuOpen || panels.active == .menu,
                                   panel: panels.active, at: now)
                }
                quickMenuCheck(at: now)
            }
            if state == .menu && menuKeys.menuOpen && !editor.active { cancelInspection() }
            if let w = target, optionHeld, previewUntil == nil, !editor.active, w.owns(event.location) {
                if state == .locked { showPointer(w) }
                if !menuKeys.menuOpen { optionClick = true }
            }
            guard target != nil, state != .menu else { return false }
            if !rightClick && previewUntil == nil { return false }
            release(restore: true)
            swallowLeft = true
            return true
        case .leftMouseUp:
            defer { swallowLeft = false }
            menuClick.up(at: ProcessInfo.processInfo.systemUptime)
            if state == .menu, let w = target, w.owns(event.location) {
                let now = ProcessInfo.processInfo.systemUptime
                quickMenuCheck(at: now)
                editorSchedule.interaction(at: now)
            }
            if !swallowLeft, let w = target, state == .menu, menuKeys.menuOpen, !optionHeld,
               returnMode == .visual, canInspect, !CGEventSource.keyState(.combinedSessionState, key: 53),
               w.rect.contains(event.location) {
                inspect(w, reason: .click)
            }
            return swallowLeft
        case .leftMouseDragged: return swallowLeft
        default: return false
        }
    }

    private var physicalInputAllowed: Bool {
        running && access.ready && enabled && state == .locked && external.isLocked &&
        !optionHeld && !menuKeys.zHeld && !menuKeys.menuOpen && !editor.active && previewUntil == nil &&
        CGEventSource.flagsState(.combinedSessionState).intersection([.maskAlternate, .maskControl, .maskCommand]).isEmpty
    }

    private func acceptsButtons(_ w: PlayWindow) -> Bool {
        !rightClick && physicalInputAllowed && PlayWindow.foreground()?.processIdentifier == w.pid && w.ownsAnchor
    }

    private func canSendGesture(in w: PlayWindow, beginning: Bool) -> Bool {
        gestureTarget.allows(session: sessionID, now: ProcessInfo.processInfo.systemUptime, locked: external.isLocked,
                             beginning: beginning, front: { w.stillFront }, hit: { w.ownsAnchor },
                             finishedAt: { ProcessInfo.processInfo.systemUptime })
    }

    private func postKey(_ stroke: ButtonKeys.Stroke, in w: PlayWindow) {
        guard let event = CGEvent(keyboardEventSource: output.source, virtualKey: stroke.code,
                                  keyDown: stroke.down) else { return }
        event.flags = []
        // Never redirect an outstanding key-up to the newly focused app.
        if PlayWindow.foreground()?.processIdentifier == w.pid {
            event.post(tap: .cgSessionEventTap)
        } else if !stroke.down && NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier == PlayWindow.id {
            event.postToPid(w.pid)
        }
    }

    private func mouseButton(_ usage: UInt32, down: Bool) {
        guard let w = target else { return }
        if down {
            guard acceptsButtons(w), ShortcutFilter.permitsMouseKey(usage: usage,
                hardware: { CGEventSource.keyState(.hidSystemState, key: $0) },
                session: { CGEventSource.keyState(.combinedSessionState, key: $0) }) else { return }
            // Avoid inserting a stray letter during the first input frame,
            // even if the preceding F or click was faster than our poll.
            guard safeToMapButton(in: w), acceptsButtons(w) else { return }
        }
        guard let stroke = buttonKeys.update(usage: usage, down: down) else { return }
        postKey(stroke, in: w)
        // A click may be shorter than the regular keyboard polling interval.
        if stroke.code == 3 && down {
            _ = handleMenuKeys(in: w, now: ProcessInfo.processInfo.systemUptime)
        }
    }

    private func finishButtons(_ w: PlayWindow, returningTo point: CGPoint? = nil) {
        for stroke in buttonKeys.releaseAll() { postKey(stroke, in: w) }
        finishZoom(w, returningTo: point)
    }

    private func publishZoom() {
        guard zoomPacing.dirty else { return }
        let (counts, summary) = zoomPacing.read()
        var detail = summary
        if activeRoute.pixelBased {
            detail += "\n\(activeRoute.rawValue) · 每格 \(wheelPixels) 像素，转向中发送 \(pixelDuringTurn) 次。"
        }
        if activeRoute == .isolated {
            detail += "\n试滚节奏 · 收尾转向 \(quietTurns) 次，隔离位移 \(suppressedMotion) 批，主动转向 \(intentionalReturns) 次，合并 \(previewWheel.combined) 次，过期 \(previewWheel.expired) 次。"
        }
        if counts != lastZoom { lastZoom = counts }
        if detail != zoomDetail { zoomDetail = detail }
    }

    private func zoom(_ ticks: Int) {
        guard ticks != 0, let w = target, previewUntil == nil else { return }
        if !visibility.attempted { concealIfLocked(in: w) }
        // A larger window can still contain the old anchor. On a fresh
        // wheel burst, verify the actual bounds, even when hit-testing
        // would accept that stale point. No query per smooth substep.
        let stamp = ProcessInfo.processInfo.systemUptime
        if stamp - max(lastCheck, lastWheelCheck) > 0.080 {
            guard w.stillFront, w.isCurrent() else {
                zoomPacing.received(ticks: ticks)
                zoomPacing.blocked()
                suspendForWindow(w)
                return
            }
            lastWheelCheck = stamp
        }
        if activeRoute == .isolated {
            zoomPacing.received(ticks: ticks)
            guard canZoom, w.stillFront else { zoomPacing.blocked(); finishZoom(w); return }
            let now = ProcessInfo.processInfo.systemUptime
            if let end = classicZoom.deadline, now >= end, previewWheel.pending == 0 { finishZoom(w) }
            let wasTurning = channel.active == .turn || motion.scrolling || refreshGate.waiting
            if !previewWheel.active {
                // The preview has no camera packet in the middle of a pinch.
                // Do not release the mouse, held buttons, or keyboard here.
                if wasTurning { quietTurns += 1 }
                finishTurning(w)
                timing.pendingSince = nil
                refreshDriver.pause()
                refreshGate.pause()
                delivery.reset()
                _ = external.pendingMovement()
                gestureTarget.invalidate()
            }
            previewWheel.offer(ticks, at: ProcessInfo.processInfo.systemUptime, endingTurn: wasTurning)
            return
        }
        submitZoom(ticks, in: w)
        if !observedZoom && physicalInputAllowed { observeInputPosition(in: w, zoom: true) }
    }

    private var canZoom: Bool {
        if let end = previewUntil {
            return running && enabled && state == .preview && zoomPreview != nil &&
                ProcessInfo.processInfo.systemUptime < end &&
                CGEventSource.flagsState(.combinedSessionState).intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty
        }
        return physicalInputAllowed
    }

    private func submitZoom(_ ticks: Int, in w: PlayWindow) {
        if activeRoute != .isolated || zoomPreview != nil {
            zoomPacing.received(ticks: zoomPreview == nil ? ticks : 0)
        }
        guard canZoom else { zoomPacing.blocked(); finishZoom(w); return }
        let now = ProcessInfo.processInfo.systemUptime
        if activeRoute.pixelBased {
            guard w.stillFront, w.ownsAnchor,
                  let wheel = output.wheel(ticks, pixels: wheelPixels, reverse: reverseWheel,
                                           route: activeRoute, at: w.anchor), canZoom, w.stillFront
            else { zoomPacing.blocked(); checkWindowSoon(); return }
            // Only the wheel has zero phases. Do not put it through
            // channel.turn or change the camera's active contact.
            if channel.active == .turn { pixelDuringTurn += 1 }
            wheel.post(tap: .cgSessionEventTap)
            zoomPacing.sent(at: ProcessInfo.processInfo.systemUptime, more: false)
            if zoomPreview != nil { previewSteps += 1 }
            return
        }
        if activeRoute.singleStep {
            // Same anchor, privacy gate, timing and independent posting as
            // build 5.6. The timer, not the next packet, closes this contact.
            guard w.stillFront, w.ownsAnchor else {
                zoomPacing.blocked()
                checkWindowSoon()
                if activeRoute == .isolated { finishZoom(w) }
                return
            }
            let samples = classicZoom.turn(ticks, now: ProcessInfo.processInfo.systemUptime, reverse: reverseWheel)
            for sample in samples {
                if !postIndependentZoom(sample, to: w) { break }
            }
            return
        }
        if let deadline = wheelZoom.deadline, now >= deadline { finishZoom(w) }
        if activeRoute == .pinch && channel.active != .pinch { pinchGrace.began(at: now) }
        let starting = activeRoute == .smooth ? wheelZoom.deadline == nil : channel.active != .pinch
        guard canSendGesture(in: w, beginning: starting) else {
            zoomPacing.blocked()
            finishZoom(w)
            checkWindowSoon()
            return
        }
        let samples = wheelZoom.turn(ticks, now: ProcessInfo.processInfo.systemUptime, reverse: reverseWheel)
        for sample in samples {
            if !postSmoothZoom(sample, to: w) { break }
        }
    }

    private func advanceZoom(_ w: PlayWindow, at now: Double) {
        guard let deadline = wheelZoom.deadline else { return }
        guard now < deadline, canZoom else { finishZoom(w); return }
        guard wheelZoom.due(at: now) else { return }
        let starting = activeRoute == .pinch && channel.active != .pinch
        guard canSendGesture(in: w, beginning: starting) else { finishZoom(w); return }
        guard let sample = wheelZoom.advance(at: ProcessInfo.processInfo.systemUptime) else {
            if !wheelZoom.changing { zoomPacing.stop() }
            return
        }
        _ = postSmoothZoom(sample, to: w)
    }

    private func postSmoothZoom(_ sample: Zoom.Sample, to w: PlayWindow) -> Bool {
        if activeRoute == .smooth { return postIndependentZoom(sample, to: w) }
        guard activeRoute == .pinch, dispatch(channel.pinch(sample), to: w) else {
            finishZoom(w)
            return false
        }
        return true
    }

    // The 5.6 and 5.7 code posted a magnification without ending the
    // camera, altering the display gate or sending a replacement wheel.
    private func postIndependentZoom(_ sample: Zoom.Sample, to w: PlayWindow) -> Bool {
        guard let event = sample.event(source: output.source, at: w.anchor) else {
            finishZoom(w)
            lockStatus = "当前系统无法生成捏合手势"
            return false
        }
        guard canZoom, w.stillFront else {
            zoomPacing.blocked()
            finishZoom(w)
            return false
        }
        event.post(tap: .cgSessionEventTap)
        recordZoom(sample, replacingTurn: false)
        return true
    }

    private func recordZoom(_ sample: Zoom.Sample, replacingTurn: Bool) {
        switch sample.phase {
        case .begin: zoomPacing.began(afterScroll: replacingTurn)
        case .change:
            zoomPacing.sent(at: ProcessInfo.processInfo.systemUptime, more: wheelZoom.changing)
            if zoomPreview != nil { previewSteps += 1 }
        case .end: zoomPacing.ended()
        }
    }

    // At most three packets: end the previous gesture, begin the next, then
    // apply the current delta. No queue or animation timer is added here.
    private func dispatch(_ packets: [GestureChannel.Packet], to w: PlayWindow,
                          closing: Bool = false, returningTo point: CGPoint? = nil) -> Bool {
        let replacingTurn = channel.active == .turn && packets.contains(GestureChannel.pinchStart)
        for packet in packets {
            let event: CGEvent?
            switch packet {
            case .turn(let p): event = output.event(p, at: w.anchor)
            case .independent(let p): event = output.event(p, at: w.anchor, independent: true)
            case .pinch(let s): event = s.event(source: output.source, at: w.anchor)
            }
            guard let event else {
                if case .pinch = packet { lockStatus = "当前系统无法生成捏合手势" }
                return false
            }
            if closing {
                guard packet == channel.end, sendEnd(event, to: w, returningTo: point) else { return false }
            } else {
                guard w.stillFront else { return false }
                event.post(tap: .cgSessionEventTap)
            }
            channel.posted(packet)
            switch packet {
            case .turn(let p):
                gestureSummary.record(p.phase)
                if !observedTurn && p.phase == .began && !closing && external.isLocked {
                    observeInputPosition(in: w, zoom: false)
                }
                count += 1
            case .independent:
                gestureSummary.independent += 1
                count += 1
            case .pinch(let s):
                recordZoom(s, replacingTurn: replacingTurn)
            }
        }
        return true
    }

    private func finishZoom(_ w: PlayWindow, returningTo point: CGPoint? = nil) {
        pinchGrace = PinchGrace()
        zoomPacing.stop()
        if activeRoute == .isolated { previewWheel.reset() }
        let last = activeRoute.singleStep ? classicZoom.finish() : wheelZoom.finish()
        if activeRoute == .pinch {
            if channel.active == .pinch { _ = dispatch([GestureChannel.pinchEnd], to: w, closing: true, returningTo: point) }
        } else if let last, let event = last.event(source: output.source, at: w.anchor),
                  sendEnd(event, to: w, returningTo: point) {
            recordZoom(last, replacingTurn: false)
        }
    }

    // Only a zero-delta end marker may be targeted to the original game
    // after a focus change. Never post a leftover gesture to the next app.
    private func sendEnd(_ event: CGEvent, to w: PlayWindow, returningTo point: CGPoint? = nil) -> Bool {
        var direct = w.stillFront && w.ownsAnchor
        if direct, let point {
            let destination = w.endPoint(point, owned: w.owns)
            // If a sheet covered the return point, avoid a session event
            // at the old edge. Only send an end marker to the game itself.
            direct = destination == point
            if direct { event.location = destination }
        }
        if direct, w.stillFront {
            event.post(tap: .cgSessionEventTap)
        } else if NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier == PlayWindow.id {
            event.postToPid(w.pid)
        } else { return false }
        return true
    }

    private func finishTurning(_ w: PlayWindow, returningTo point: CGPoint? = nil) {
        _ = motion.finish()
        if let end = channel.end { _ = dispatch([end], to: w, closing: true, returningTo: point) }
        channel = GestureChannel()
    }

    private func move(_ dx: Double, _ dy: Double, in w: PlayWindow) {
        guard !optionHeld, !editor.active, state == .locked, dx != 0 || dy != 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if activeRoute == .isolated && previewWheel.active {
            if !previewWheel.intentional(dx,dy,at: now) { suppressedMotion += 1; return }
            intentionalReturns += 1
            finishZoom(w)
        }
        timing.receive(at: now)
        if activeRoute == .pinch && (channel.active == .pinch || pinchGrace.waiting) {
            guard let delta = pinchGrace.offer(dx, dy, at: now) else { return }
            applyMotion(delta.0, delta.1, in: w, at: now)
        } else {
            applyMotion(dx, dy, in: w, at: now)
        }
    }

    private func applyMotion(_ dx: Double, _ dy: Double, in w: PlayWindow, at now: Double) {
        motion.add(dx: dx, dy: dy)
        if synchronizedTurns {
            if !refreshGate.awake { refreshDriver.wake() }
            if refreshGate.offer(at: now) { flush(at: now, to: w) }
            return
        }
        if isImmediate { adjustCadence(at: now, moving: true) }
        if isImmediate && delivery.offer(dx: dx, dy: dy, now: now, paced: paced) {
            flush(at: now, to: w)
        }
    }

    private func displayFrame() {
        guard synchronizedTurns, let w = target, state == .locked, refreshGate.waiting,
              !optionHeld, !editor.active, !menuKeys.menuOpen else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if refreshGate.frame(at: now) { flush(at: now, to: w) }
    }

    // An explicit, bounded diagnostic uses the same phase generator and route as live motion.
    func preview(zoom direction: Int = 0) {
        guard (-1...1).contains(direction) else { return }
        guard canPreview, let app = NSRunningApplication.runningApplications(withBundleIdentifier: PlayWindow.id)
            .first(where: { !$0.isTerminated && $0.activationPolicy == .regular }) else {
            note = "请先打开光·遇，停在可以自由转动镜头的场景。"
            return
        }
        previewPending = true
        note = "请在 10 秒内将光·遇切到前台。"
        app.activate(options: [])
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.tryPreview(pid: app.processIdentifier, deadline: deadline, direction: direction)
        }
    }

    private func tryPreview(pid: pid_t, deadline: Double, direction: Int) {
        guard running, previewPending else { return }
        sync()
        guard previewPending else { return }
        let window = PlayWindow.find(placement: gesturePlacement)
        guard state == .ready, let w = window, w.pid == pid, w.ownsAnchor else {
            if ProcessInfo.processInfo.systemUptime < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.tryPreview(pid: pid, deadline: deadline, direction: direction)
                }
                return
            }
            previewPending = false
            if state != .ready { note = "光·遇未置前。请将游戏切到前台再试。" }
            else if window?.pid != pid { note = "找不到游戏主窗口。请展开游戏窗口后重试。" }
            else { note = "游戏画面被遮挡。移开浮窗后再试。" }
            return
        }
        previewPending = false
        if direction != 0 && EditorProbe.present(pid: pid) != false {
            note = "请先关闭聊天输入框，回到普通游戏画面后再试。"
            return
        }
        guard let pointer = CGEvent(source: nil)?.location,
              begin(w, from: pointer, preview: true, direction: direction) else {
            note = "未能定位光标。请检查权限并保持游戏在前台。"
            return
        }
    }

    private func begin(_ w: PlayWindow, from origin: CGPoint, preview: Bool, direction: Int = 0) -> Bool {
        guard currentAccess().ready else { sync(); return false }
        if canInspect && manualPrimed != w.pid &&
            proof?.ready(w, now: ProcessInfo.processInfo.systemUptime, started: frames.didStart) != true { return false }
        let editorResult = EditorProbe.present(pid: w.pid)
        let editing = !preview && editorResult == true
        let prepared = proof != nil
        if canInspect && manualPrimed != w.pid {
            guard proof?.ready(w, now: ProcessInfo.processInfo.systemUptime, started: frames.didStart) == true,
                  editorResult == false, !dragging, w.isCurrent(),
                  CGEventSource.flagsState(.combinedSessionState).intersection([.maskAlternate, .maskCommand, .maskControl]).isEmpty,
                  !CGEventSource.keyState(.combinedSessionState, key: 53),
                  let point = CGEvent(source: nil)?.location, preview || w.owns(point) else { return false }
        }
        guard access.ready, target == nil, w.stillFront, PlayWindow.foreground()?.processIdentifier == w.pid,
              w.safeAnchor else { return false }
        if !editing && !positionPointer(in: w, exclusive: false) { return false }
        proof = nil
        target = w
        gestureSummary = GestureSummary()
        nextLockAttempt = 0
        sessionID &+= 1
        menuKeys.reset()
        zFadeUntil = -Double.infinity
        editorSchedule = EditorSchedule()
        resumeAt = nil
        shortcuts = ShortcutFilter()
        optionHeld = false
        if !preview {
            lockStatus = ""
            lastZoom = ""
            zoomDetail = ""
        }
        mouseOrigin = origin
        lastCheck = ProcessInfo.processInfo.systemUptime
        nextWindowRefresh = lastCheck + 0.20
        nextPanelCheck = lastCheck + ReturnPolicy.watchInterval
        lastSafetyCheck = lastCheck
        lastCursorCheck = lastCheck
        delivery.reset()
        timing.reset()
        isImmediate = response == .immediate && !preview
        synchronizedTurns = response == .synced && !preview
        activeRoute = zoomRoute
        previewWheel = PreviewWheel()
        quietTurns = 0; suppressedMotion = 0; intentionalReturns = 0
        pixelDuringTurn = 0
        previewSteps = 0
        zoomPreview = preview ? ZoomPreview(direction: direction, start: lastCheck) : nil
        refreshGate = RefreshGate()
        if synchronizedTurns { refreshDriver.attach(at: w.anchor) }
        if isImmediate || synchronizedTurns {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "光·遇鼠标视角")
        }
        previewUntil = preview ? lastCheck + 0.42 : nil
        count = 0
        note = zoomPreview != nil ? "正在测试\(activeRoute.rawValue)，按 Esc 停止。" : ""
        update(preview ? .preview : .locked)
        if !preview {
            windowObserver.start(w.pid)
            if prepared { frames.returning(false) } else { watchMenu(in: w) }
        } else if prepared {
            frames.stop()
        }
        if editing { protectEditor(in: w, source: "置前") }
        cadence = MotionCadence()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(cadence.nanos), leeway: .microseconds(400))
        timer.setEventHandler { [weak self] in self?.step() }
        scheduler = timer
        timer.resume()
        return true
    }

    private func adjustCadence(at now: Double, moving: Bool) {
        guard cadence.change(at: now, moving: moving) else { return }
        let interval = DispatchTimeInterval.nanoseconds(cadence.nanos)
        scheduler?.schedule(deadline: .now() + interval, repeating: interval,
                            leeway: .microseconds(cadence.active ? 150 : 400))
    }

    @discardableResult private func positionPointer(in w: PlayWindow, exclusive: Bool) -> Bool {
        guard let point = w.cursorPoint(exclusive: exclusive), w.stillFront else { return false }
        let alreadyThere = CGEvent(source: nil).map {
            abs($0.location.x - point.x) + abs($0.location.y - point.y) <= 1
        } ?? false
        guard alreadyThere || CGWarpMouseCursorPosition(point) == .success else { return false }
        restingPoint = point
        return true
    }

    private func concealIfLocked(in w: PlayWindow) {
        guard hideWhileTurning, !visibility.attempted, physicalInputAllowed,
              transition == nil, w.stillFront, w.ownsAnchor else { return }
        visibility.conceal()
    }

    private func parkMouse(in w: PlayWindow, positioned: Bool = false) {
        lockStatus = rightClick ? "已锁定触发右键的外接鼠标" : "已锁定当前移动的外接鼠标"
        gestureSummary.locks += 1
        endPointerCheck()
        guard w.ownsAnchor, w.safeAnchor,
              positioned || positionPointer(in: w, exclusive: true),
              let point = restingPoint, w.stillFront, w.ownsSurface(point) else {
            cursorDetail = "游戏窗口被遮挡，未移动光标"
            return
        }
        observedTurn = false
        observedZoom = false
        inputPositionDetail = ""
        concealIfLocked(in: w)
        visibilityDetail = hideWhileTurning ? visibility.diagnostic() : "隐藏已关闭"
        cursorDetail = "已请求停在" + (w.usesRightEdge ? "全屏右下侧" :
            (point.y < w.rect.minY + 32 ? "标题栏" : "下边缘"))
        let ticket = pointerTicket
        for delay in [0.045, 0.32, 0.85] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let b = self, let location = b.readPosition(ticket: ticket, in: w) else { return }
                b.cursorDetail = "锁定后 \(Int((delay * 1000).rounded())) ms · " + location
            }
        }
    }

    private func readPosition(ticket: UInt64, in w: PlayWindow) -> String? {
        guard pointerTicket == ticket, state == .locked, external.isLocked, transition == nil,
              !optionHeld, !menuKeys.menuOpen, !editor.active, let point = restingPoint, w.stillFront else { return nil }
        let mouse = NSEvent.mouseLocation
        let current = CGPoint(x: mouse.x, y: CGDisplayBounds(CGMainDisplayID()).height - mouse.y)
        let status = hideWhileTurning ? visibility.diagnostic() : "隐藏已关闭"
        if visibilityDetail != status { visibilityDetail = status }
        return PointerCheck.location(current, in: w, goal: point)
    }

    private func observeInputPosition(in w: PlayWindow, zoom: Bool) {
        if zoom { observedZoom = true } else { observedTurn = true }
        let ticket = pointerTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) { [weak self] in
            guard let self, let location = self.readPosition(ticket: ticket, in: w) else { return }
            let line = (zoom ? "缩放后" : "转向后") + " · " + location
            self.inputPositionDetail = self.inputPositionDetail.isEmpty ? line : self.inputPositionDetail + "\n" + line
        }
    }

    private func endPointerCheck() { pointerTicket &+= 1 }

    private func showPointer(_ w: PlayWindow, restoreOrigin: Bool = true) {
        endPointerCheck()
        gestureTarget.invalidate()
        resumeAt = nil
        resumeStart = nil
        lockRetries = 0
        let now = ProcessInfo.processInfo.systemUptime
        motionCheckAt = now + 0.4
        guard state == .locked else { return }
        nextWindowRefresh = now + 0.20
        let locked = external.isLocked
        let times = visibility.openMenu(position: {
            guard restoreOrigin, w.stillFront,
                  let point = w.menuPoint(origin: mouseOrigin, usable: {
                      PlayWindow.safeToPlace($0) && w.owns($0)
                  }), w.stillFront, CGWarpMouseCursorPosition(point) == .success else { return nil }
            return point
        }, finish: { point in
            finishButtons(w, returningTo: point)
            finishTurning(w, returningTo: point)
        }, release: {
            if locked { external.pauseForMenu() }
        })
        sessionID &+= 1
        delivery.reset()
        refreshGate.pause()
        refreshDriver.pause()
        timing.pendingSince = nil
        if locked {
            gestureSummary.releases += 1
            lockStatus = "已临时释放外接鼠标"
        }
        restingPoint = nil
        update(.menu)
        if restoreOrigin && locked {
            let report = String(format: "显示请求 %.1f ms · 释放完成 %.1f ms", times.request * 1000, times.complete * 1000)
            revealDetail = report
            let id = sessionID
            // Read only. Never pull a moving pointer back, or unwind a hide
            // count that belongs to the game. Ignore an earlier session.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                guard let self, self.sessionID == id, self.state == .menu, w.stillFront,
                      let visible = self.visibility.reportedVisible else { return }
                let elapsed = (ProcessInfo.processInfo.systemUptime - now) * 1000
                self.revealDetail = report + String(format: "，%.0f ms 时系统报告", elapsed) + (visible ? "可见" : "隐藏")
            }
        }
        frames.returning(true)
    }

    private func cancelInspection() {
        frames.cancelRequest()
        inspectionID &+= 1
        inspectionReason = nil
    }

    private func quickMenuCheck(at now: Double, interaction: Bool = false) {
        frames.interaction(at: now)
        panels.action(at: now, interaction: interaction)
        editor.clicked(at: now)
    }

    private func stopPreparing() {
        guard proof != nil else { return }
        proof = nil
        frames.stop()
        frames = GameFrame()
    }

    private func prepareForGame() -> Bool {
        guard let w = PlayWindow.find(placement: gesturePlacement, preparing: true), w.stillFront, w.ownsAnchor else {
            stopPreparing()
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if proof?.matches(w) != true || frames.shouldRetry(at: now) {
            stopPreparing()
            proof = EntryProof(w)
            watchMenu(in: w, preparing: true)
            return false
        }
        return proof?.ready(w, now: now, started: frames.didStart) == true
    }

    private func watchMenu(in w: PlayWindow, preparing: Bool = false) {
        guard returnMode == .visual, canInspect else { return }
        frames.watch(w, free: state == .menu, reduceLoad: reduceLoad, preparing: preparing) { [weak self] reading, stamp in
            guard let self else { return }
            if self.target == nil {
                guard self.running, self.enabled, self.canInspect, w.stillFront,
                      self.proof?.matches(w) == true else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.proof?.observe(reading, stamp: stamp, now: now, started: self.frames.didStart)
                if self.state == .preparing,
                   self.proof?.ready(w, now: now, started: self.frames.didStart) == true {
                    self.sync()
                }
                return
            }
            self.observePanel(reading, at: stamp, in: w)
        }
    }

    // A WindowServer geometry query can block for a whole display interval.
    // Keep a single query off the input loop, never buffer work. Event sends
    // still check foreground, with a one-frame maximum age for a locked
    // external mouse's continuous gesture at the same fixed anchor.
    private func checkWindowSoon() {
        guard target != nil, previewUntil == nil else { return }
        nextWindowRefresh = 0
        rapidChecksUntil = ProcessInfo.processInfo.systemUptime + 0.55
        gestureTarget.invalidate()
    }

    private var dragging: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left) ||
            CGEventSource.buttonState(.combinedSessionState, button: .right)
    }

    // A geometry change suspends an existing visit. Do not consume a new
    // automatic-entry token or discard the identity of a closed HID interface.
    private func suspendForWindow(_ w: PlayWindow) {
        guard let current = target, current.sameWindow(as: w), current.rect == w.rect else { return }
        guard previewUntil == nil, w.stillFront else {
            release(restore: false, rememberMouse: !w.stillFront)
            return
        }
        guard transition == nil else { checkWindowSoon(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if state == .locked {
            parkedBeforeResize = w.parkedForResize(current: CGEvent(source: nil)?.location,
                                                   resting: restingPoint, modifier: optionHeld)
            showPointer(w, restoreOrigin: false)
        }
        transition = WindowTransition(from: w, at: now)
        awaitingDevice = external.canResume
        deferredInspection = inspectionReason == .watch ? nil : inspectionReason
        cancelInspection()
        sessionID &+= 1
        gestureTarget.invalidate()
        refreshDriver.stop()
        refreshGate = RefreshGate()
        if let summary = frames.summary { lastCapture = summary }
        frames.stop()
        frames = GameFrame()
        resumeAt = nil
        if awaitingDevice { lockStatus = "窗口切换中，已临时释放外接鼠标" }
        returnResult = "正在确认游戏窗口"
        checkWindowSoon()
    }

    private func refreshWindow(_ w: PlayWindow, now: Double) {
        guard now >= nextWindowRefresh, !refreshingWindow else { return }
        let free = state == .menu
        if free && dragging {
            nextWindowRefresh = now + 0.025
            return
        }
        let recovering = transition != nil
        nextWindowRefresh = now + (transition?.interval(at: now) ??
            (now < rapidChecksUntil ? 0.045 : (free || !reduceLoad ? 0.20 : 0.32)))
        let id = sessionID
        let placement = gesturePlacement
        refreshingWindow = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let live = recovering ? w.visibleReplacement(placement: placement) : w.refreshed()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshingWindow = false
                guard self.sessionID == id, let target = self.target, target.sameWindow(as: w),
                      target.rect == w.rect, (self.state == .menu) == free else { return }
                guard w.stillFront else { self.release(restore: false, rememberMouse: true); return }
                let stamp = ProcessInfo.processInfo.systemUptime
                if recovering {
                    let usable = live.map {
                        stamp - now < 0.12 && !self.dragging && $0.safeAnchor &&
                        $0.ownsAnchor && $0.stillFront
                    } ?? false
                    let ready = self.transition?.sample(live, at: stamp, usable: usable) == true
                    if ready, let live { self.adoptWindow(live.resolved(), now: stamp) }
                    else if usable { self.nextWindowRefresh = min(self.nextWindowRefresh, stamp + 0.017) }
                    return
                }
                guard let live, live.rect == w.rect, stamp - now < 0.60,
                      free ? w.ownsAnchor : self.canSendGesture(in: w, beginning: false) else {
                    self.suspendForWindow(w)
                    return
                }
                self.lastCheck = stamp
            }
        }
    }

    private func adoptWindow(_ live: PlayWindow, now: Double) {
        guard let pending = transition, live.pid == pending.original.pid,
              live.stillFront, state == .menu, !dragging else { return }
        transition = nil
        let reason = deferredInspection
        deferredInspection = nil
        cancelInspection()
        target = live
        sessionID &+= 1
        gestureTarget.invalidate()
        lastCheck = now
        nextWindowRefresh = now + 0.05
        rapidChecksUntil = now + 0.5
        if synchronizedTurns { refreshDriver.attach(at: live.anchor) }
        noEditorAt = nil
        panels.reframe(at: now)
        watchMenu(in: live)
        recoveredWindows += 1
        lastTransitionTime = Int((now - pending.started) * 1000)
        reportWindow()
        returnResult = "游戏窗口已更新"
        if editor.active { return }
        if let reason, reason != .watch, returnMode == .visual, canInspect,
           !menuKeys.zHeld && !optionHeld {
            inspect(live, reason: reason)
        } else if !menuKeys.menuOpen && !optionHeld && !menuKeys.zHeld {
            resumeStart = now
            resumeAt = now
        }
    }

    private func reportWindow() {
        windowDetail = "已更新游戏窗口 \(recoveredWindows) 次，接回原鼠标 \(recoveredDevices) 次。" +
            (recoveredWindows == 0 ? "" : "上次确认新窗口 \(lastTransitionTime) ms。")
    }

    // A contraction may leave our own parked cursor outside the new bounds.
    // Never interpret a pointer the user moved outside as a request to relock.
    private func canReturn(at point: CGPoint, in w: PlayWindow) -> Bool {
        if w.owns(point) { return true }
        guard let parked = parkedBeforeResize else { return false }
        return abs(parked.x - point.x) + abs(parked.y - point.y) <= 1 && w.ownsAnchor
    }

    // All state transitions stay on the input loop. A click may leave a panel
    // in place, close it without Esc, or replace it with another panel. Never
    // infer the outcome of a social interaction from the button alone.
    private func observePanel(_ reading: PanelReading, at stamp: Double, in captured: PlayWindow) {
        // Preparing the screen stream can precede full-screen confirmation.
        // Always use the resolved live anchor for gesture cleanup and return.
        guard running, enabled, canInspect, returnMode == .visual, previewUntil == nil,
              let w = target, w.sameWindow(as: captured), w.rect == captured.rect,
              state == .locked || state == .menu, w.stillFront else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // In this client the friend name and the chat editor can both expose
        // a Cancel action. Only rearm input after two fresh negative AX probes.
        let cue = reading.cue
        // The held quick menu leaves the wing visible. Its action tiles
        // and return glyphs cannot create a persistent E/settings panel.
        // Still honour real dialogs, friends and text input opened from it.
        if LivePanels.isQuickMenu(cue, held: menuKeys.zHeld, fading: stamp < zFadeUntil,
                                  otherMenu: menuKeys.menuOpen) { return }
        let priorAbsence = noEditorAt
        let openingFriend = cue == .friends && panels.checkFriendControl(at: stamp, friendKeys: reading.friendKeys)
        let leaving = (editor.active || panels.nativeFriend) && panels.active?.identifiablePanel == true && cue == .play
        let probe = (openingFriend || leaving) && stamp > panels.last && now - stamp <= 0.095
        let control = probe ? (editor.active ? EditorProbe.present(pid: w.pid) :
                               EditorProbe.panelControl(pid: w.pid)) : nil
        let friendGone = panels.nativeFriend && leaving && control == false
        noEditorAt = leaving && control == false ? stamp : nil
        // A temporary overlay or a drag must not consume a transition that
        // was never applied. Retry it when the game is visible again.
        var next = panels
        let change = next.observe(cue, at: stamp, now: now, control: control, friendKeys: reading.friendKeys)
        if change != .none {
            // A transition can only free the pointer or queue a return. The
            // actual return checks geometry again before seizing a device.
            guard w.stillFront, w.ownsAnchor else { return }
        }
        panels = next
        switch change {
        case .none: break
        case .opened(let kind, let first):
            if kind.identifiablePanel { menuClick.reset() }
            guard !menuKeys.actionsOpen || kind.identifiablePanel else { return }
            if !kind.identifiablePanel && (editor.active || menuKeys.chatting) { return }
            cancelInspection()
            optionClick = false
            verifyFriendExit = false
            shortcuts.protectHeld()
            menuKeys.reconcile(visible: true, chat: kind == .chat, actions: kind == .actions)
            recoveryTap.reset()
            // A cancellable friend label alone is not an active chat editor.
            // The separate editor poll is still live while a panel is open.
            let wasLocked = state == .locked
            showPointer(w)
            let duration = (ProcessInfo.processInfo.systemUptime - first) * 1000
            let label: String
            switch kind {
            case .friends: label = "好友互动栏"
            case .actions: label = "动作栏"
            case .dialog: label = "确认弹窗"
            case .chat: label = "聊天栏"
            default: label = "菜单"
            }
            interactionResult = "实时 · " + label
            if wasLocked {
                lastPopup = String(format: "%@释放 %.0f ms", label, duration)
            }
        case .closed(let kind, let first):
            guard state == .menu, kind.identifiablePanel || (!menuKeys.actionsOpen && !menuKeys.chatting) else { return }
            if editor.active {
                // No two clean observations? Keep the editor's normal close
                // and timeout logic. A missing AX response is never a close.
                guard noEditorAt != nil, friendGone || priorAbsence.map({ stamp - $0 <= 0.090 }) == true else { return }
                editor = ChatEditor()
            }
            verifyFriendExit = friendGone
            noEditorAt = nil
            cancelInspection()
            menuKeys.reconcile(visible: false)
            shortcuts.protectHeld()
            optionClick = false
            resumeStart = first
            resumeAt = now
            returnResult = kind == .friends ? "好友栏已关闭" : "已回到场景"
            // The usual return path rechecks buttons, Esc, Option, position,
            // window and editor before touching the actual HID interface.
        }
    }

    // Only one bounded sequence may act on this session. Any new action or
    // focus change invalidates both scheduled deadlines and in-flight results.
    private func inspect(_ w: PlayWindow, reason: ReturnPolicy.Reason) {
        guard !editor.active else { return }
        if transition != nil {
            if reason != .watch { deferredInspection = reason }
            return
        }
        if menuKeys.zHeld && !menuKeys.menuOpen && reason != .back && reason != .editorClosed { return }
        cancelInspection()
        let token = inspectionID
        let session = sessionID
        let started = ProcessInfo.processInfo.systemUptime
        var after = started
        var firstDialogRequest: Double?
        let exitingChat = reason == .editorClosed || (reason == .back && menuKeys.edge == .chatClosed)
        var policy = ReturnPolicy(reason, expectedMenu: menuKeys.menuOpen,
                                  protectChat: menuKeys.chatting || exitingChat)
        inspectionReason = reason
        resumeAt = nil
        if reason == .back || reason == .optionClick || reason == .editorClosed {
            menuKeys.reconcile(visible: true)
        }
        func valid(_ bridge: Bridge) -> Bool {
            guard bridge.inspectionID == token else { return false }
            guard bridge.running, bridge.returnMode == .visual,
                  bridge.target?.number == w.number, bridge.target?.pid == w.pid,
                  PlayWindow.foreground()?.processIdentifier == w.pid else {
                bridge.cancelInspection()
                return false
            }
            if reason == .watch && (bridge.sessionID != session || bridge.state != .locked ||
                bridge.optionHeld || bridge.menuKeys.menuOpen || bridge.editor.active ||
                bridge.target?.rect != w.rect || !bridge.canInspect) {
                bridge.cancelInspection()
                return false
            }
            return true
        }
        func resolve(_ bridge: Bridge, _ cue: MenuCue?, timeout: Bool = false) {
            guard valid(bridge) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let decision = policy.evaluate(cue, elapsed: timeout ? 2 : now - started)
            if case .retry(let deadline) = decision {
                if cue == .chat && bridge.state == .menu {
                    bridge.menuKeys.reconcile(visible: true, chat: true)
                    bridge.shortcuts.protectHeld()
                }
                schedule(bridge, offset: deadline)
                return
            }
            bridge.cancelInspection()
            let visible = decision == .keep ||
                (bridge.panels.active?.identifiablePanel == true && bridge.panels.recent(now))
            // A negative or stale background check never changes the controls.
            if reason == .watch && (!visible || !w.isCurrent()) { return }
            let message: String
            switch cue {
            case .chat: message = "聊天栏"
            case .friends: message = "好友互动栏"
            case .actions: message = "动作栏"
            case .dialog: message = "确认弹窗"
            case .menu: message = "有返回提示"
            case .play: message = "已见光翼"
            case .uncertain: message = "提示不明确"
            case nil: message = "未取得画面"
            }
            bridge.menuKeys.reconcile(visible: visible, chat: cue == .chat, actions: cue == .actions)
            switch reason {
            case .watch: bridge.interactionResult = "自动识别 · " + message
            case .activation: bridge.interactionResult = "置前 · " + message
            case .optionClick: bridge.interactionResult = bridge.cursorKey.symbol + " 点击 · " + message
            case .interaction: bridge.interactionResult = "F/G · " + message
            case .back: bridge.returnResult = "Esc · " + message
            case .click: bridge.returnResult = "点击 · " + message
            case .modifier: bridge.returnResult = bridge.cursorKey.symbol + " · " + message
            case .editorClosed: bridge.returnResult = "输入结束 · " + message
            case .motion:
                if !visible { bridge.returnResult = "自动关闭 · " + message }
            }
            if visible || bridge.optionHeld {
                if bridge.state != .menu {
                    bridge.showPointer(w)
                    if cue == .dialog, visible, let firstDialogRequest, bridge.state == .menu {
                        let ms = (ProcessInfo.processInfo.systemUptime - firstDialogRequest) * 1000
                        bridge.lastPopup = String(format: "弹窗取帧至释放 %.0f ms", ms)
                    }
                }
                bridge.motionCheckAt = now + (reason == .motion ? 0.20 : 0.32)
            } else if bridge.state == .menu {
                bridge.shortcuts.protectHeld()
                bridge.resumeStart = started
                bridge.resumeAt = now
            }
        }
        func schedule(_ bridge: Bridge, offset: Double) {
            let delay = max(0, started + offset - ProcessInfo.processInfo.systemUptime)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak bridge] in
                guard let bridge, valid(bridge) else { return }
                guard bridge.target?.rect == w.rect else {
                    resolve(bridge, nil)
                    return
                }
                let requestedAt = ProcessInfo.processInfo.systemUptime
                if bridge.state == .locked { bridge.nextPanelCheck = requestedAt + ReturnPolicy.watchInterval }
                let floor = max(after, started + offset - 0.012)
                // A frame used in this round predates its completion. Fence
                // the next round even when its nominal deadline was missed.
                bridge.frames.inspect(w, after: floor, interaction: reason == .interaction, proactive: reason == .watch || reason == .activation,
                                      valid: { [weak bridge] in bridge.map(valid) == true }) { [weak bridge] cue in
                    guard let bridge, valid(bridge) else { return }
                    after = ProcessInfo.processInfo.systemUptime
                    if cue == .dialog {
                        if firstDialogRequest == nil { firstDialogRequest = requestedAt }
                    } else { firstDialogRequest = nil }
                    resolve(bridge, cue)
                }
            }
        }
        schedule(self, offset: policy.firstDelay)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { [weak self] in
            if let self { resolve(self, nil, timeout: true) }
        }
    }

    private func protectEditor(in w: PlayWindow, source: String) {
        cancelInspection()
        editor.detected(now: ProcessInfo.processInfo.systemUptime)
        optionClick = false
        shortcuts.protectHeld()
        recoveryTap.reset()
        showPointer(w)
        interactionResult = panels.active == .friends ? "好友互动栏 · 控件保护" : source + " · 输入保护"
    }

    private func safeToMapButton(in w: PlayWindow) -> Bool {
        guard !editor.active, !menuKeys.chatting else { return false }
        guard let present = EditorProbe.present(pid: w.pid) else {
            lockStatus = "暂时无法检查输入框，已略过这次鼠标按键"
            return false
        }
        if present { protectEditor(in: w, source: "鼠标") }
        else if lockStatus.hasPrefix("暂时无法检查") { lockStatus = "已锁定当前移动的外接鼠标" }
        return !present
    }

    // Observe an editor that appeared after any game action. Only one probe
    // may be outstanding. Drop an answer after a focus or control change.
    private func checkForEditor(in w: PlayWindow, now: Double) {
        guard !editor.active, !editorProbePending, editorSchedule.due(at: now) else { return }
        let id = sessionID
        editorProbePending = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = EditorProbe.present(pid: w.pid)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.editorProbePending = false
                guard found == true, self.sessionID == id, self.running, self.enabled,
                      !self.editor.active, self.previewUntil == nil,
                      self.target?.number == w.number, self.target?.pid == w.pid,
                      PlayWindow.foreground()?.processIdentifier == w.pid,
                      ProcessInfo.processInfo.systemUptime - now < 0.35 else { return }
                self.protectEditor(in: w, source: "聊天")
            }
        }
    }

    // While editing, only Enter and Esc are needed. No chat text is logged.
    private func handleMenuKeys(in w: PlayWindow, now: Double) -> Bool {
        let modifiers = CGEventSource.flagsState(.combinedSessionState)
        let modified = !modifiers.intersection([.maskCommand, .maskControl]).isEmpty
        let (esc, enter) = ShortcutFilter.controls(modified: modified || modifiers.contains(.maskAlternate)) {
            CGEventSource.keyState(.combinedSessionState, key: $0)
        }
        if esc { menuClick.reset() }
        if previewUntil == nil {
            let change = editor.sample(enter: enter, escape: esc, now: now) { EditorProbe.present(pid: w.pid) }
            switch change {
            case .started:
                protectEditor(in: w, source: "Enter")
            case .closed:
                shortcuts.protectHeld()
                optionClick = false
                // A submitted or dismissed editor can expose a chat panel,
                // another menu, or the world. Clear any pre-editor held keys.
                if returnMode == .visual && canInspect {
                    menuKeys.reset()
                    inspect(w, reason: .editorClosed)
                } else if !menuKeys.menuOpen {
                    resumeAt = now
                    resumeStart = now
                }
                return true
            case .emergency:
                release(restore: true)
                return true
            case .none: break
            }
            if editor.active { return true }
            checkForEditor(in: w, now: now)
        }
        if previewUntil != nil {
            if esc { release(restore: true) }
            return esc
        }
        let wasZ = menuKeys.zHeld
        let buttons = shortcuts.buttons(typing: menuKeys.chatting, modified: modified, mouseF: buttonKeys.fDown,
                                        trackingZ: wasZ) {
            CGEventSource.keyState(.combinedSessionState, key: $0)
        }
        // Esc can close Settings while Option is still pressed.
        if optionClick && esc && !menuKeys.menuOpen {
            menuKeys.reconcile(visible: true)
        }
        let wasMenu = menuKeys.menuOpen
        let action = menuKeys.sample(buttons: buttons, escape: esc, option: optionHeld, now: now,
                                     depthLimit: returnMode.limit, deferInteraction: returnMode == .visual)
        if wasZ != menuKeys.zHeld && action != .release {
            quickMenuCheck(at: now)
            if !menuKeys.menuOpen && !wasMenu {
                cancelInspection()
                panels.clear()
                optionClick = false
                recoveryTap.reset()
            }
            if menuKeys.zHeld {
                interactionResult = "Z · 按住释放"
                showPointer(w)
            } else {
                zFadeUntil = now + 0.090
                nextPanelCheck = max(nextPanelCheck, zFadeUntil)
                if !menuKeys.menuOpen { returnResult = "Z · 已松开" }
            }
        }
        if menuKeys.edge != .none {
            quickMenuCheck(at: now, interaction: menuKeys.edge == .interaction && state == .locked &&
                !optionHeld && !wasMenu && !menuKeys.menuOpen && !menuKeys.zHeld && !editor.active)
            editorSchedule.interaction(at: now)
            // A burst of F/G presses or left clicks must not keep resetting
            // the confirmation timer before it can obtain the second frame.
            if menuKeys.edge == .interaction, state == .locked, !optionHeld, !menuKeys.menuOpen,
               inspectionReason == .interaction { return false }
            cancelInspection()
            recoveryTap.reset()
            motionCheckAt = now + 0.4
            optionClick = false
            if menuKeys.edge == .shortcut && menuKeys.actionsOpen { interactionResult = "E · 动作栏" }
            if menuKeys.edge == .actionsClosed { returnResult = "E · 收起动作栏" }
            if menuKeys.edge == .interaction && !wasMenu && returnMode == .visual && !canInspect {
                interactionResult = "F/G · 无画面，保持视角"
            }
            if returnMode == .visual && canInspect {
                if menuKeys.edge == .interaction && state == .locked && !optionHeld && panels.recent(now) {
                    // Live frames already cover this interaction. If output
                    // stalls, the snapshot watchdog takes over automatically.
                    return false
                }
                if menuKeys.edge == .interaction && (state == .locked || !wasMenu) {
                    inspect(w, reason: .interaction)
                    if optionHeld { showPointer(w) }
                    return state == .menu
                }
                if menuKeys.edge == .pop || menuKeys.edge == .chatClosed {
                    inspect(w, reason: .back)
                    return state == .menu
                }
            }
            if state == .locked && menuKeys.menuOpen { showPointer(w) }
        }
        if optionHeld && state == .locked { showPointer(w) }
        switch action {
        case .release:
            release(restore: true)
            return true
        case .open:
            showPointer(w)
            return true
        case .resume:
            if state == .menu {
                if optionClick && returnMode == .visual && canInspect {
                    optionClick = false
                    inspect(w, reason: .optionClick)
                    return true
                }
                optionClick = false
                shortcuts.protectHeld()
                resumeStart = now
                resumeAt = now + 0.008
            }
        case .none: break
        }
        guard state == .menu else { return false }
        if transition != nil || menuKeys.zHeld { return true }
        // Walking out of range closes the wardrobe with no key or click.
        // A passive chat panel may close by clicking away without pressing Esc.
        if !esc && !optionHeld && menuKeys.menuOpen && !editor.active && !inspecting &&
            (panels.active == nil || !panels.recent(now)) &&
            returnMode == .visual && canInspect && now >= motionCheckAt + 0.40 &&
            !CGEventSource.buttonState(.combinedSessionState, button: .left) &&
            !CGEventSource.buttonState(.combinedSessionState, button: .right) {
            inspect(w, reason: .motion)
        }
        guard let time = resumeAt, now >= time, !esc, !optionHeld, !menuKeys.menuOpen, !inspecting else { return true }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) ||
           CGEventSource.buttonState(.combinedSessionState, button: .right) {
            resumeAt = now + 0.025
            return true
        }
        // Both the live panel path and the one-shot click path can see the
        // same transient gameplay frames. Guard their common commit point.
        let walking = menuClick.waiting && !modified && !editor.active && !menuKeys.chatting &&
            [CGKeyCode(13), 0, 1, 2].contains { CGEventSource.keyState(.combinedSessionState, key: $0) }
        switch menuClick.beforeLock(at: now, walking: walking) {
        case .wait: return true
        case .check:
            inspect(w, reason: .motion)
            return true
        case .normal: break
        }
        // Never seize the device while a physical click is held or after an app switch.
        guard PlayWindow.foreground()?.processIdentifier == w.pid else {
            release(restore: false)
            return true
        }
        guard w.safeAnchor, w.isCurrent() else {
            suspendForWindow(w)
            return true
        }
        guard let point = CGEvent(source: nil)?.location, canReturn(at: point, in: w) else {
            // A pointer on the title bar or outside the game is not consent
            // to grab it. Wait until it re-enters the same foreground window.
            if let start = resumeStart, now - start > 0.18,
               returnResult != "等待光标回到游戏画面" { returnResult = "等待光标回到游戏画面" }
            resumeAt = now + 0.045
            return true
        }
        let present = EditorProbe.present(pid: w.pid)
        if present == true {
            protectEditor(in: w, source: "返回")
            return true
        }
        if present == nil && (verifyFriendExit || returnMode == .visual) {
            let delayed = resumeStart.map { now - $0 > 0.22 } == true
            if delayed && returnResult != "等待输入框状态" { returnResult = "等待输入框状态" }
            resumeAt = now + (delayed ? 0.085 : 0.025)
            return true
        }
        let origin = CGEvent(source: nil)?.location
        let canReturn = CameraReturn.decision(
            frontmost: PlayWindow.foreground()?.processIdentifier == w.pid,
            inside: origin.map { self.canReturn(at: $0, in: w) } == true,
            modifier: optionHeld || !CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskControl, .maskCommand, .maskAlternate]).isEmpty,
            escape: CGEventSource.keyState(.combinedSessionState, key: 53),
            clicking: CGEventSource.buttonState(.combinedSessionState, button: .left) ||
                CGEventSource.buttonState(.combinedSessionState, button: .right),
            menu: menuKeys.menuOpen, editing: editor.active, inspecting: inspecting)
        if canReturn == .release {
            release(restore: false)
            return true
        }
        guard canReturn == .resume, let origin else {
            resumeAt = now + 0.025
            return true
        }
        // AX may have yielded to a Space change during the editor query.
        guard w.stillFront, w.isCurrent(), !dragging else {
            suspendForWindow(w)
            return true
        }
        if external.canResume && lockExternal && !external.resumeAfterMenu() {
            lockRetries += 1
            if lockRetries < 3 {
                resumeAt = now + 0.045
                return true
            }
            external.stop()
            nextProbe = 0
            lockStatus = "原鼠标暂时无法独占，已恢复普通转换"
            listenForMouse()
        }
        resumeAt = nil
        lockRetries = 0
        guard w.stillFront, w.ownsAnchor, positionPointer(in: w, exclusive: external.isLocked) else {
            if external.isLocked { external.pauseForMenu() }
            suspendForWindow(w)
            return true
        }
        // A saved gesture location isn't the user's last free pointer position.
        // Keep the last valid origin across a resize if the user didn't move.
        if parkedBeforeResize == nil { mouseOrigin = origin }
        parkedBeforeResize = nil
        frames.returning(false)
        lastCheck = now
        nextWindowRefresh = now + 0.20
        lastCursorCheck = now
        shortcuts.protectHeld()
        panels.clear()
        noEditorAt = nil
        verifyFriendExit = false
        sessionID &+= 1
        if returnResult.hasPrefix("等待") { returnResult = "已回到场景" }
        update(.locked)
        if external.isLocked {
            parkMouse(in: w, positioned: true)
            if awaitingDevice {
                recoveredDevices += 1
                reportWindow()
            }
        } else { listenForMouse() }
        awaitingDevice = false
        if let start = resumeStart {
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            lastReturn = String(format: "上次恢复视角 %.0f ms", ms)
        }
        resumeStart = nil
        recoveryTap.reset()
        return true
    }

    private func step() {
        guard let w = target else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if cadence.active { adjustCadence(at: now, moving: false) }
        if let end = classicZoom.deadline, now >= end, previewWheel.pending == 0 { finishZoom(w) }
        if now - lastSafetyCheck >= 0.007 {
            lastSafetyCheck = now
            guard w.stillFront else {
                release(restore: false, rememberMouse: true)
                return
            }
            if state == .menu, optionHeld, !CGEventSource.flagsState(.combinedSessionState).contains(cursorKey.mask),
               !CGEventSource.flagsState(.hidSystemState).contains(cursorKey.mask) {
                optionHeld = false
                checkWindowSoon()
            }
            refreshWindow(w, now: now)
            if handleMenuKeys(in: w, now: now) { return }
        }
        if state == .menu { return }
        if wheelZoom.deadline != nil { advanceZoom(w, at: now) }
        if pinchGrace.waiting, state == .locked, let (dx,dy) = pinchGrace.due(at: now) {
            applyMotion(dx,dy,in: w,at: now)
            if target == nil { return }
        }
        // A stalled window service must not keep an exclusive grab alive.
        if now - lastCheck > 0.70 { suspendForWindow(w); return }
        // Independent deadline: one foreground game probe at a time, including
        // while moving. Never accumulate missed frames when capture is slow.
        if now >= nextPanelCheck, !inspecting, !panels.recent(now), !frames.waitingForNextFrame(at: now),
           state == .locked, returnMode == .visual, canInspect,
           previewUntil == nil, !optionHeld, !menuKeys.menuOpen, !editor.active {
            nextPanelCheck = now + ReturnPolicy.watchInterval
            inspect(w, reason: .watch)
        }
        if let end = previewUntil {
            if now >= end { release(restore: true); return }
            if zoomPreview != nil {
                if !canZoom { release(restore: true); return }
                if let direction = zoomPreview?.take(at: now) { submitZoom(direction, in: w) }
                return
            }
            motion.add(dx: 4, dy: 0)
        }
        if activeRoute == .isolated && previewWheel.active {
            guard canZoom else { finishZoom(w); return }
            if let amount = previewWheel.take(at: now) { submitZoom(amount, in: w) }
            return
        }
        if synchronizedTurns {
            let wasAwake = refreshGate.awake
            let ready = refreshGate.timer(at: now, linked: refreshDriver.connected)
            if wasAwake && !refreshGate.awake { refreshDriver.pause() }
            if ready || (!refreshGate.waiting && motion.scrolling) { flush(at: now, to: w) }
        } else if !isImmediate || !delivery.hasPending || delivery.drain(now: now, paced: paced) {
            flush(at: now, to: w)
        }
    }

    private func flush(at now: Double, to w: PlayWindow) {
        guard !optionHeld, !editor.active, !menuKeys.menuOpen else { return }
        // After the first queued report no further main-queue hops are
        // needed until the display link or its safety timer drains the batch.
        if synchronizedTurns, let (dx, dy) = external.pendingMovement() {
            motion.add(dx: dx, dy: dy)
        }
        let pulses = motion.tick(now: now, fast: isImmediate, continuous: paced || synchronizedTurns)
        let inputTime = timing.pendingSince
        timing.pendingSince = nil
        guard !pulses.isEmpty else { return }
        let starting = pulses.contains { $0.phase == .began } || channel.active == .pinch
        guard canSendGesture(in: w, beginning: starting) else {
            suspendForWindow(w)
            return
        }
        if !external.isLocked, now - lastCursorCheck >= 0.016 {
            lastCursorCheck = now
            if let parked = restingPoint, let position = CGEvent(source: nil)?.location,
               abs(position.x - parked.x) + abs(position.y - parked.y) > 4 {
                guard positionPointer(in: w, exclusive: false) else {
                    suspendForWindow(w)
                    return
                }
                gestureSummary.recenters += 1
            }
        }
        let before = count
        for pulse in pulses {
            if !dispatch(channel.turn(pulse, independent: false), to: w) {
                suspendForWindow(w)
                return
            }
        }
        if count > before, let inputTime, pulses.last?.phase != .ended {
            let posted = ProcessInfo.processInfo.systemUptime
            if synchronizedTurns { refreshGate.posted(at: posted) }
            else if paced { delivery.posted(at: posted) }
            timing.record(seconds: posted - inputTime)
        }
    }

    private func release(restore: Bool, rememberMouse: Bool = false) {
        visibility.reveal()
        endPointerCheck()
        menuClick.reset()
        stopPreparing()
        manualPrimed = nil
        guard let w = target else { return }
        if rememberMouse, !rightClick, enabled, running, previewUntil == nil {
            // The game can already be active again before sync() runs.
            autoEntry.reset()
            previousMouse = lockExternal ? external.previous(pid: w.pid, at: ProcessInfo.processInfo.systemUptime) : nil
            if let stamp = previousMouse?.stamp {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    if self?.previousMouse?.stamp == stamp { self?.previousMouse = nil }
                }
            }
        } else { previousMouse = nil }
        windowObserver.stop()
        transition = nil
        deferredInspection = nil
        parkedBeforeResize = nil
        awaitingDevice = false
        rapidChecksUntil = 0
        gestureTarget.invalidate()
        finishButtons(w)
        finishTurning(w)
        editor = ChatEditor()
        cancelInspection()
        if let summary = frames.summary { lastCapture = summary }
        frames.stop()
        frames = GameFrame()
        panels = LivePanels()
        noEditorAt = nil
        verifyFriendExit = false
        recoveryTap.reset()
        resumeStart = nil
        sessionID &+= 1
        menuKeys.reset()
        optionClick = false
        optionHeld = false
        resumeAt = nil
        if external.isLocked || external.canResume {
            external.stop()
            nextProbe = 0
            lockStatus = "上次已锁定外接鼠标，现已释放"
        } else if !rightClick && external.listening {
            external.stop()
            nextProbe = 0
        }
        scheduler?.cancel()
        scheduler = nil
        refreshDriver.stop()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        delivery.reset()
        let wasPreview = previewUntil != nil
        previewUntil = nil
        target = nil
        if restore, state != .menu, PlayWindow.foreground()?.processIdentifier == w.pid,
           w.ownsAnchor, w.stillFront {
            if let mouseOrigin, PlayWindow.safeToPlace(mouseOrigin), w.owns(mouseOrigin) {
                CGWarpMouseCursorPosition(mouseOrigin)
            } else if w.usesRightEdge, let safe = w.cursorPoint(exclusive: false), w.stillFront {
                CGWarpMouseCursorPosition(safe)
            }
        }
        mouseOrigin = nil
        restingPoint = nil
        total = count
        if !wasPreview {
            lastTiming = timing.summary
            lastGestures = gestureSummary.detail + (synchronizedTurns ? "\n" + refreshGate.detail : "")
            publishZoom()
        }
        zoomPacing = ZoomPacing()
        timing.reset()
        if wasPreview {
            if let p = zoomPreview {
                note = "\(activeRoute.rawValue)试\(p.direction > 0 ? "上" : "下")滚 \(5 - p.remaining) 格，已发 \(previewSteps) 步。"
            } else { note = "试转已结束，已发送 \(count) 个滚动事件。" }
        }
        zoomPreview = nil
        update(.ready)
        let ended = sessionID
        if lockExternal && running {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionID == ended, self.running, self.target == nil else { return }
                self.sync()
            }
        }
    }
}
