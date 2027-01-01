// All sampling deadlines are measured from the original input, not from a
// previous capture. A slow capture skips obsolete deadlines instead of queuing.
struct ReturnPolicy {
    // A spontaneous modal must not have to wait for the slower window watchdog.
    static let watchInterval = 0.082
    private static let interactionChecks = [0.055, 0.095, 0.140, 0.190, 0.245, 0.300, 0.355, 0.410]
    // A cross AND a check on one baseline form a much stronger signal than
    // a single edge hint. Still require a second matching frame for each.
    private static func confirmationDelay(_ cue: MenuCue?) -> Double {
        switch cue {
        case .dialog, .friends, .actions: return 0.020
        case .chat: return 0.032
        default: return 0.060
        }
    }
    enum Reason: CaseIterable { case back, click, modifier, interaction, activation, optionClick, motion, watch, editorClosed }
    enum Decision: Equatable { case resume, keep, retry(Double) }

    let reason: Reason
    private let expectedMenu: Bool
    private var sawMenu = false
    private var firstHint: MenuCue?
    private let protectChat: Bool

    init(_ reason: Reason, expectedMenu: Bool, protectChat: Bool = false) {
        self.reason = reason
        self.expectedMenu = expectedMenu
        self.protectChat = protectChat
    }

    var firstDelay: Double {
        switch reason {
        case .back, .click, .modifier: return 0.012
        case .motion, .watch, .editorClosed: return 0
        case .interaction: return 0.020
        case .activation: return 0.045
        case .optionClick: return 0.015
        }
    }

    mutating func evaluate(_ observation: MenuCue?, elapsed: Double) -> Decision {
        // Dialogs must win over any visible wing during menu close animations.
        let cue: MenuCue? = observation?.identifiablePanel == true ? .menu : observation
        switch reason {
        case .watch, .activation:
            // A stray reflection must not interrupt movement on the first
            // frame of a newly activated window either.
            guard cue == .menu, elapsed < 1.8 else { return .resume }
            if let firstHint { return observation == firstHint ? .keep : .resume }
            firstHint = observation
            return .retry(elapsed + Self.confirmationDelay(observation))
        case .motion:
            if protectChat, cue == .play, firstHint == nil, elapsed < 1.8 {
                firstHint = cue
                return .retry(elapsed + 0.085)
            }
            return cue == .play ? .resume : .keep
        case .interaction, .optionClick:
            // A single frame of F/G interaction feedback can resemble a menu.
            // Require two consecutive matches. Even the final scheduled frame
            // gets a confirmation frame if it is the first to show a panel.
            if cue == .menu {
                if elapsed >= 1.8 { return reason == .optionClick ? .keep : .resume }
                if reason == .optionClick || firstHint == observation { return .keep }
                firstHint = observation
                // In the world, only an explicit F/G and a strict menu shape
                // qualify for early resampling. One match never unlocks.
                if reason == .interaction, !expectedMenu, observation == .menu, elapsed + 0.012 <= 0.50 {
                    return .retry(elapsed + 0.012)
                }
                return .retry(elapsed + Self.confirmationDelay(observation))
            }
            if reason == .optionClick && cue == .play {
                if firstHint == .play || elapsed >= 1.8 { return .resume }
                firstHint = .play
                return .retry(elapsed + 0.018)
            }
            firstHint = nil
            // The wing can remain visible briefly while opening a panel.
            let checks = reason == .interaction ? Self.interactionChecks : [0.21, 0.41]
            if let t = checks.first(where: { $0 > elapsed + 0.008 }) { return .retry(t) }
            return reason == .optionClick && cue != .play ? .keep : .resume
        case .back, .click, .modifier, .editorClosed:
            if cue == .menu { sawMenu = true }
            if cue == .play {
                if protectChat, firstHint != .play, elapsed < 1.8 {
                    firstHint = .play
                    return .retry(elapsed + 0.016)
                }
                return .resume
            }
            firstHint = nil
            // Only give up early if no return hint was seen and this was the
            // final predicted Esc. A click alone never implies a closed menu.
            let returning = reason == .back || reason == .editorClosed
            if !sawMenu && !expectedMenu && returning && elapsed >= 0.32 { return .resume }
            if let t = [0.075, 0.145, 0.245, 0.38, 0.61, 0.94, 1.46].first(where: { $0 > elapsed + 0.008 }) {
                return .retry(t)
            }
            return sawMenu || expectedMenu || !returning ? .keep : .resume
        }
    }
}

// A deliberate pair of short, unmodified taps can clear a stale menu even
// when the wing is empty. Long holds, clicks and shortcuts cancel the pair.
struct RecoveryTap {
    private var down: Double?
    private var previous: Double?
    mutating func reset() { self = RecoveryTap() }
    mutating func change(down pressed: Bool, now: Double) -> Bool {
        if pressed {
            if down == nil { down = now }
            return false
        }
        guard let start = down, (0...0.22).contains(now - start) else { reset(); return false }
        down = nil
        if let previous, (0...0.32).contains(start - previous) { reset(); return true }
        previous = now
        return false
    }
}
