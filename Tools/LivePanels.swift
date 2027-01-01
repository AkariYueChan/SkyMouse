// A menu can disappear for several frames between choosing an item and
// displaying its confirmation. Only a click *inside an existing menu* arms
// this hold. A fresh observation is required before re-locking at its end.
struct MenuClick {
    enum Result: Equatable { case normal, wait, check }
    private var until: Double?
    private var pendingUp = false

    mutating func down(inMenu: Bool, panel: MenuCue?, at now: Double) {
        guard now.isFinite, inMenu, panel == .menu || panel == nil else { return }
        pendingUp = true
        until = now + 0.42
    }
    mutating func up(at now: Double) {
        guard pendingUp, now.isFinite else { return }
        pendingUp = false
        until = now + 0.42
    }
    mutating func reset() { self = MenuClick() }
    var waiting: Bool { until != nil }
    mutating func beforeLock(at now: Double, walking: Bool = false) -> Result {
        guard let until else { return .normal }
        // A held movement key can take the player out of wardrobe range.
        // Recheck one fresh scene immediately, without the idle click delay.
        guard walking || now >= until else { return .wait }
        reset()
        return .check
    }
}

// The live path only sees a cue and two monotonic times. Never retain an
// image, a player's name or a list of actions. Missing frames cannot close a
// menu. The wing must be positively visible again after a recognised panel.
struct LivePanels {
    static func isQuickMenu(_ cue: MenuCue, held: Bool, fading: Bool, otherMenu: Bool) -> Bool {
        (held || fading) && !otherMenu && (cue == .actions || cue == .menu)
    }

    enum Change: Equatable {
        case none
        case opened(MenuCue, Double)
        case closed(MenuCue, Double)
    }
    private(set) var active: MenuCue?
    private(set) var nativeFriend = false
    private var candidate: MenuCue?
    private var since = 0.0
    private(set) var last = -Double.infinity
    private var actionAt = -Double.infinity
    private var worldInteraction = false
    private var transient: MenuCue?

    mutating func action(at now: Double, interaction: Bool = false) {
        // A second F/G in the world may arrive between two matching frames.
        // Keep only that recent strict menu candidate, never a passive hint.
        let repeatMenu = interaction && worldInteraction && active == nil &&
            (0...0.50).contains(now - actionAt) &&
            candidate == .menu && (0...0.090).contains(now - last)
        if now - actionAt > 0.5 { transient = nil }
        actionAt = now
        worldInteraction = interaction && active == nil
        if !repeatMenu { candidate = nil }
    }

    func recent(_ now: Double) -> Bool { now >= last && now - last < 0.105 }

    // A passive Cancel is common in a normal scene. Only a full set of
    // keyboard hints can use it on the first frame after a click. A
    // geometric match must survive a second frame even during that burst.
    func checkFriendControl(at stamp: Double, friendKeys: Bool) -> Bool {
        guard active != .friends, stamp >= actionAt else { return false }
        if friendKeys && stamp - actionAt <= 0.50 { return true }
        return candidate == .friends && stamp - last <= 0.090 && stamp - since >= 0.006
    }

    mutating func clear() {
        candidate = nil
        worldInteraction = false
        active = nil
        nativeFriend = false
        transient = nil
    }

    mutating func reframe(at stamp: Double) {
        guard stamp.isFinite else { return }
        last = max(last, stamp)
        candidate = nil
        transient = nil
        nativeFriend = false
        worldInteraction = false
        actionAt = -Double.infinity
    }

    mutating func observe(_ cue: MenuCue, at stamp: Double, now: Double,
                          control: Bool? = nil, friendKeys: Bool = false) -> Change {
        guard stamp.isFinite, now.isFinite, stamp > last, stamp >= actionAt,
              stamp <= now, now - stamp <= 0.095 else { return .none }
        if stamp - last > 0.090 { candidate = nil }
        last = stamp
        // Remember a flash only to undo a temporary release. A lone frame
        // must not seize a mouse or open a menu during ordinary movement.
        let burst = stamp - actionAt <= 0.50
        if !burst { transient = nil }
        if burst && (cue.identifiablePanel || cue == .menu) { transient = cue }
        if cue == .friends && control == true && checkFriendControl(at: stamp, friendKeys: friendKeys) {
            let first = candidate == .friends ? since : stamp
            nativeFriend = true
            candidate = nil
            active = .friends
            return .opened(.friends, first)
        }
        if active == .friends && nativeFriend && cue == .play && control == false {
            clear()
            return .closed(.friends, stamp)
        }
        guard cue != .uncertain, cue != active, cue != .play || active != nil || transient != nil else {
            candidate = nil
            return .none
        }
        guard candidate == cue else {
            candidate = cue
            since = stamp
            return .none
        }
        // Single return hints can be scene feedback. Do not let them displace
        // a confirmed panel just because its tabs are moving during a scroll.
        let fastMenu = worldInteraction && burst && active == nil
        let wait = cue == .menu ? (fastMenu ? 0.012 : 0.050) : 0.006
        guard stamp - since >= wait else { return .none }
        candidate = nil
        if cue == .play {
            guard let old = active ?? transient else { return .none }
            clear()
            return .closed(old, since)
        }
        if cue == .menu, active?.identifiablePanel == true { return .none }
        nativeFriend = false
        active = cue
        return .opened(cue, since)
    }
}
