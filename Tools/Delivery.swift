import Foundation

enum CameraResponse: String, Codable, CaseIterable {
    case synced = "跟随刷新"
    case immediate = "即时响应"
    case standard = "标准"
}

// The game and the USB mouse have independent clocks. Allow a single
// nonempty batch per display callback. Never create motion from a timer.
// At low refresh rates (or a suspended display link) a safety tick drains
// real movement rather than leaving input waiting for the display.
struct RefreshGate {
    private var pendingSince: Double?
    private var lastMove = -Double.infinity
    private var lastPost = -Double.infinity
    private(set) var awake = false
    private(set) var frames = 0
    private(set) var fallbacks = 0
    private(set) var starts = 0

    mutating func offer(at now: Double) -> Bool {
        guard now.isFinite else { return false }
        let start = now - lastMove >= 0.08
        lastMove = now
        awake = true
        if pendingSince == nil { pendingSince = now }
        guard start, now - lastPost >= 0.004 else { return false }
        pendingSince = nil
        starts += 1
        return true
    }

    mutating func frame(at now: Double) -> Bool {
        guard let pendingSince, now >= pendingSince, now - lastPost >= 0.004 else { return false }
        self.pendingSince = nil
        frames += 1
        return true
    }

    mutating func timer(at now: Double, linked: Bool) -> Bool {
        guard now.isFinite else { return false }
        if pendingSince == nil {
            if now - lastMove >= 0.100 { awake = false }
            return false
        }
        guard let pendingSince, now - pendingSince >= (linked ? 0.013 : 0),
              now - lastPost >= 0.004 else { return false }
        self.pendingSince = nil
        fallbacks += 1
        return true
    }

    var waiting: Bool { pendingSince != nil }
    mutating func posted(at now: Double) { if now.isFinite { lastPost = now } }
    mutating func pause() {
        pendingSince = nil
        lastMove = -.infinity
        lastPost = -.infinity
        awake = false
    }
    var detail: String {
        "跟随刷新起步 \(starts) 批，屏幕回调 \(frames) 批，定时补发 \(fallbacks) 批。"
    }
}

// WindowServer hit testing is synchronous. On a locked external mouse the
// anchor cannot move within one continuous gesture. Allow adjacent changes
// to share a successful test for up to one 60 Hz frame. Focus is live for
// every packet. Never reuse this proof for F/Q, buttons, clicks or grabbing.
struct GestureTarget {
    private var visit: Int?
    private var checked = -Double.infinity

    mutating func invalidate() { self = GestureTarget() }

    mutating func allows(session: Int, now: Double, locked: Bool, beginning: Bool,
                         front: () -> Bool, hit: () -> Bool, finishedAt: (() -> Double)? = nil) -> Bool {
        guard now.isFinite, front() else { invalidate(); return false }
        if locked, !beginning, visit == session, now >= checked, now - checked < 1.0/60.0 { return true }
        invalidate()
        guard hit() else { return false }
        let completed = finishedAt?() ?? now
        guard completed.isFinite, completed >= now, front() else { return false }
        if locked {
            visit = session
            // Start the one-frame allowance at the answer, not when a
            // possibly slow foreground process lookup began. Never extend
            // a hit that stalled for longer than a frame.
            checked = completed - now < 1.0/60 ? completed : now
        }
        return true
    }
}

// Input is event-driven. Wake at 240 Hz only to flush the tail of a burst.
// At rest a 120 Hz timer can still poll safe-release shortcuts every 8 ms.
struct MotionCadence {
    private var until = -Double.infinity
    private(set) var active = false
    var nanos: Int { active ? 4_166_667 : 8_333_333 }

    mutating func change(at now: Double, moving: Bool) -> Bool {
        guard now.isFinite else { return false }
        if moving { until = now + 0.12 }
        let next = now < until
        guard next != active else { return false }
        active = next
        return true
    }
}

// Motion 保存实际位移。这里只记录发送时机和方向，不为每条鼠标报告排队。
struct Delivery {
    private typealias Delta = (x: Double, y: Double)
    private var pending: Delta?
    var hasPending: Bool { pending != nil }
    private var previous: Delta?
    private var sentAt: Double?
    private var postedAt: Double?
    private static let normalInterval = 0.004
    private static let reversalInterval = 0.002
    private static let minimumInterval = 0.001

    init() {}

    mutating func offer(dx: Double, dy: Double, now: Double, paced: Bool = false) -> Bool {
        guard now.isFinite, dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return false }
        pending = (dx, dy)
        guard let previous else { return flush(now) }
        // 点积为负才算反向，横向移动时轻微的垂直抖动不触发加速。
        let reversed = dx * previous.x + dy * previous.y < 0
        // Start on the first packet. In paced mode aim for one same-direction
        // change per 120 Hz display interval. A reversal does not wait a frame.
        let interval = paced ? (reversed ? 0.0025 : 0.0078) :
            (reversed ? Self.reversalInterval : Self.normalInterval)
        if paced && !separated(at: now) { return false }
        return elapsed(now) >= interval && flush(now)
    }

    mutating func drain(now: Double, paced: Bool = false) -> Bool {
        guard pending != nil, now.isFinite, elapsed(now) >= (paced ? 0.0065 : Self.minimumInterval),
              !paced || separated(at: now) else { return false }
        return flush(now)
    }

    // A synchronous hit test can finish several ms after the report arrived.
    // Don't emit a second batch immediately after that delayed posting.
    mutating func posted(at time: Double) { if time.isFinite { postedAt = time } }
    private func separated(at now: Double) -> Bool {
        guard let postedAt, now >= postedAt else { return true }
        return now - postedAt + 1e-9 >= 0.002
    }

    mutating func reset() {
        self = Delivery()
    }

    private func elapsed(_ now: Double) -> Double {
        guard let sentAt, now >= sentAt else { return .infinity }
        return now - sentAt + 1e-9  // 抵消浮点时间戳在毫秒边界处的舍入误差。
    }

    private mutating func flush(_ now: Double) -> Bool {
        previous = pending
        pending = nil
        sentAt = now
        return true
    }
}

// 仅轮询 Esc 的按住时长，不拦截游戏自身的按键操作。
struct HoldEscape {
    private static let threshold = 0.55
    private var started: Double?
    private var lastSample: Double?
    private var fired = false

    init() {}

    mutating func sample(down: Bool, at now: Double) -> Bool {
        guard down else {
            reset()
            return false
        }
        guard !fired else { return false }
        guard now.isFinite else {
            reset()
            return false
        }
        // 遇到倒退或超过一秒的采样空白，从当前按下状态重新计时。
        defer { self.lastSample = now }
        guard let started, let lastSample, now >= lastSample, now - lastSample <= 1 else {
            self.started = now
            return false
        }
        guard now >= started + Self.threshold else { return false }
        fired = true
        return true
    }

    mutating func reset() {
        self = HoldEscape()
    }
}

struct MenuButtons: OptionSet {
    let rawValue: UInt8
    static let chat = Self(rawValue: 1)
    static let z = Self(rawValue: 2)
    static let f = Self(rawValue: 4)
    static let g = Self(rawValue: 8)
    static let actions = Self(rawValue: 16)

    static func poll(_ down: (UInt16) -> Bool) -> Self {
        var buttons: Self = []
        if down(8) { buttons.insert(.chat) }
        if down(6) { buttons.insert(.z) }
        if down(14) { buttons.insert(.actions) }
        if down(3) { buttons.insert(.f) }
        if down(5) { buttons.insert(.g) }
        return buttons
    }
}

// Keep held shortcut keys from firing as the user exits a menu. A held
// E must not suppress the next new F, or vice versa. Only the five shortcut
// keys are queried, and none of them are queried while typing.
struct ShortcutFilter {
    private var blocked: MenuButtons = []
    private var suppressExisting = false

    mutating func protectHeld() { suppressExisting = true }

    static func controls(modified: Bool, down: (UInt16) -> Bool) -> (escape: Bool, enter: Bool) {
        (down(53), !modified && (down(36) || down(76)))
    }

    mutating func buttons(typing: Bool, modified: Bool, mouseF: Bool, trackingZ: Bool = false,
                          down: (UInt16) -> Bool) -> MenuButtons {
        guard !typing else { protectHeld(); return [] }
        var pressed = MenuButtons.poll(down)
        if mouseF { pressed.insert(.f) }
        blocked.formIntersection(pressed)
        if suppressExisting || modified { blocked = pressed }
        // A protection edge may suppress a fresh shortcut. It must not turn
        // an already held Z into a fictitious key-up.
        if trackingZ { blocked.remove(.z) }
        suppressExisting = false
        return pressed.subtracting(blocked)
    }

    static func permitsMouseKey(usage: UInt32, hardware: (UInt16) -> Bool,
                                session: (UInt16) -> Bool) -> Bool {
        guard usage == 1 || usage == 2, !hardware(usage == 1 ? 3 : 12) else { return false }
        let control = controls(modified: false, down: session)
        return !control.escape && !control.enter && !session(8) && !session(14) && !session(6)
    }
}

// Enter, a contextual action, a click or an existing editor on activation can
// all start editing. Require two clean observations before rearming F and Q.
struct ChatEditor {
    private var nextCheck: Double?
    private var firstAbsence: Double?
    private var enterHeld = false
    private var fastUntil = 0.0
    private var hold = HoldEscape()
    var active: Bool { nextCheck != nil }
    enum Change: Equatable { case none, started, closed, emergency }
    mutating func detected(now: Double) {
        firstAbsence = nil
        if !active {
            nextCheck = now + 0.025
            fastUntil = now + 0.24
            hold.reset()
        }
    }

    mutating func clicked(at now: Double) {
        guard let nextCheck else { return }
        fastUntil = now + 0.25
        self.nextCheck = min(nextCheck, now + 0.010)
        firstAbsence = nil
    }

    mutating func sample(enter: Bool, escape: Bool, now: Double, hasField: () -> Bool?) -> Change {
        defer { enterHeld = enter }
        if let nextCheck {
            if hold.sample(down: escape, at: now) {
                self = ChatEditor()
                return .emergency
            }
            guard !escape, !enter else {
                firstAbsence = nil
                self.nextCheck = min(nextCheck, now + 0.010)
                fastUntil = now + 0.25
                return .none
            }
            guard now >= nextCheck else { return .none }
            self.nextCheck = now + (now < fastUntil ? 0.025 : 0.13)
            if hasField() == false {
                guard firstAbsence != nil else {
                    firstAbsence = now
                    self.nextCheck = now + (now < fastUntil ? 0.012 : 0.055)
                    return .none
                }
                firstAbsence = nil
                self.nextCheck = nil
                return .closed
            }
            firstAbsence = nil
        } else if enter && !enterHeld && !escape {
            firstAbsence = nil
            nextCheck = now + 0.25
            hold.reset()
            return .started
        }
        return .none
    }
}

enum ReturnMode: String, Codable, CaseIterable {
    case visual = "画面识别", single = "一次返回", two = "最多两层", layered = "逐层返回"
    var limit: Int {
        switch self {
        case .visual, .two: return 2
        case .single: return 1
        case .layered: return .max
        }
    }
}

struct MenuKeys {
    enum Action: Equatable { case none, open, resume, release }
    enum Edge: Equatable { case none, interaction, shortcut, escapeDown, pop, chatClosed, actionsClosed }

    private(set) var edge: Edge = .none
    private(set) var depth = 0
    private(set) var chatting = false
    private(set) var actionsOpen = false
    private(set) var zHeld = false
    var menuOpen: Bool { depth > 0 }
    private var optionDown = false
    private var held: MenuButtons = []
    private var escapeDown = false
    private var closeOnEscapeUp = false
    private var released = false
    private var hold = HoldEscape()

    init() {}

    mutating func reset() {
        self = MenuKeys()
    }

    // Do not reset held keys or Option when the picture corrects a depth estimate.
    mutating func reconcile(visible: Bool, chat: Bool = false, actions: Bool = false) {
        depth = visible ? max(1, depth) : 0
        if visible && chat { chatting = true; actionsOpen = false }
        if visible && actions && !chat { chatting = false; actionsOpen = true }
        if !visible { chatting = false; actionsOpen = false }
    }

    mutating func sample(buttons: MenuButtons, escape: Bool, option: Bool, now: Double,
                         depthLimit: Int = Int.max, deferInteraction: Bool = false) -> Action {
        edge = .none
        if released {
            if !escape && !option && buttons.isEmpty { reset() }
            return .none
        }
        if hold.sample(down: escape, at: now) {
            reconcile(visible: false)
            zHeld = false
            released = true
            return .release
        }
        // Z owns the cursor only while held in the world. It is also a tab
        // shortcut inside existing panels. Never make it a persistent layer.
        let hadCursor = menuOpen || optionDown || zHeld
        var fresh = buttons.subtracting(held)
        zHeld = buttons.contains(.z) && (zHeld || (fresh.contains(.z) && !menuOpen && !chatting && !escape))
        fresh.remove(.z)
        if escape && !escapeDown {
            edge = .escapeDown
            closeOnEscapeUp = menuOpen
            if !menuOpen { depth = 1 }
        } else if !escape && escapeDown {
            if closeOnEscapeUp {
                edge = chatting ? .chatClosed : .pop
                depth = max(0, depth - 1)
                chatting = false
                if !menuOpen { actionsOpen = false }
            }
            closeOnEscapeUp = false
        } else if !escape && !chatting && !fresh.isEmpty {
            let interaction = !fresh.intersection([.f, .g]).isEmpty
            edge = interaction ? .interaction : .shortcut
            // C can also switch tabs in the constellation menu.
            if fresh.contains(.chat) && !menuOpen {
                chatting = true
                depth = 1
                edge = .shortcut
            } else if fresh.contains(.actions) {
                edge = .shortcut
                if !menuOpen {
                    actionsOpen = true
                    depth = 1
                } else if actionsOpen && depth == 1 {
                    reconcile(visible: false)
                    edge = .actionsClosed
                }
            } else if interaction && !menuOpen && deferInteraction {
                // A world interaction is not a menu until the game shows one.
                // Keep held keys so an F held across several frames cannot reopen it.
                edge = .interaction
            } else if !menuOpen {
                depth = 1
            } else if interaction && depth < depthLimit {
                depth += 1
            }
        }
        held = buttons
        escapeDown = escape
        optionDown = option
        let needsCursor = menuOpen || option || zHeld
        guard hadCursor != needsCursor else { return .none }
        return needsCursor ? .open : .resume
    }
}

// Local processing time only. Keep up to 2048 elapsed durations, no event data.
struct SendTimes {
    var pendingSince: Double?
    private var samples: [Double] = []
    private var index = 0

    mutating func receive(at time: Double) {
        if pendingSince == nil { pendingSince = time }
    }

    mutating func record(seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if samples.count < 2048 { samples.append(seconds) }
        else { samples[index] = seconds }
        index = (index + 1) % 2048
    }

    var summary: String {
        guard !samples.isEmpty else { return "" }
        let ordered = samples.sorted()
        let mid = (ordered[(ordered.count - 1) / 2] + ordered[ordered.count / 2]) / 2
        let p95 = ordered[(ordered.count * 95 + 99) / 100 - 1]
        return String(format: "中位 %.2f ms   ·   P95 %.2f ms", mid * 1000, p95 * 1000)
    }

    mutating func reset() { self = SendTimes() }
}
