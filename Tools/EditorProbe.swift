import AppKit
import ApplicationServices

// PlayCover also advertises Cancel on passive labels, menu clocks and the
// scene container. None of those can accept text. A cancellable child is a
// second cue for a visually recognised panel only, never an editor by itself.
// Never query AXValue, AXDescription, AXTitle or selected text.
enum EditorProbe {
    enum Kind { case none, panel, editable }

    static func kind(role: String, depth: Int, actions: [String] = []) -> Kind {
        if role == kAXTextFieldRole || role == kAXTextAreaRole { return .editable }
        if depth > 0 && (role == kAXStaticTextRole || role == kAXGroupRole || role == "AXText")
            && actions.contains(kAXCancelAction) { return .panel }
        return .none
    }

    static func present(pid: pid_t) -> Bool? {
        probe(pid: pid, includePanels: false).map { $0 == .editable }
    }

    static func panelControl(pid: pid_t) -> Bool? {
        probe(pid: pid, includePanels: true).map { $0 != .none }
    }

    static func isSingleScene(count: Int, role: String?, subrole: String?) -> Bool {
        count == 1 && role == kAXWindowRole && subrole == kAXStandardWindowSubrole
    }

    /// Only called for the foreground game's own SceneWindow. An IPC failure
    /// is distinct from observing an empty game scene.
    private static func probe(pid: pid_t, includePanels: Bool) -> Kind? {
        guard let game = NSRunningApplication(processIdentifier: pid),
              game.isActive, !game.isHidden, !game.isTerminated,
              game.bundleIdentifier == PlayWindow.id else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.035
        func available(_ e: AXUIElement) -> Bool {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            AXUIElementSetMessagingTimeout(e, 0.014)
            return true
        }
        func textAttribute(_ element: AXUIElement, _ key: String) -> String? {
            guard available(element) else { return nil }
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
            return result as? String
        }
        func list(_ element: AXUIElement, _ key: String) -> [AXUIElement]? {
            guard available(element) else { return nil }
            var result: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, key as CFString, &result) {
            case .success: return result as? [AXUIElement]
            case .noValue, .attributeUnsupported: return []
            default: return nil
            }
        }
        guard let windows = list(app, kAXWindowsAttribute), let first = windows.first else { return nil }
        let scene: AXUIElement
        if let named = windows.prefix(8).first(where: { textAttribute($0, kAXIdentifierAttribute) == "SceneWindow" }) {
            scene = named
        } else {
            // A new build may rename the scene. Never choose between multiple
            // anonymous windows, accept a dialog or infer identity from its title.
            guard windows.count == 1, isSingleScene(count: windows.count,
                      role: textAttribute(first, kAXRoleAttribute),
                      subrole: textAttribute(first, kAXSubroleAttribute)) else { return nil }
            scene = first
        }
        guard let content = list(scene, kAXChildrenAttribute)?.first else { return nil }
        // The scene's content always needs both role and children. Obtain
        // those two attributes together; fall back to the single-attribute
        // reads on older bridges that return a partial array or an AXError.
        var contentRole: String?
        var contentChildren: [AXUIElement]?
        if available(content) {
            var pair: CFArray?
            let names = [kAXRoleAttribute, kAXChildrenAttribute] as CFArray
            if AXUIElementCopyMultipleAttributeValues(content, names, [], &pair) == .success,
               let values = pair as? [Any], values.count == 2 {
                contentRole = values[0] as? String
                contentChildren = values[1] as? [AXUIElement]
            }
        }
        var pending: [(AXUIElement, Int)] = [(content, 0)]
        var uncertain = false
        var index = 0
        while index < pending.count {
            let (element, depth) = pending[index]
            index += 1
            guard let role = (depth == 0 ? contentRole : nil) ?? textAttribute(element, kAXRoleAttribute) else { return nil }
            if kind(role: role, depth: depth) == .editable { return .editable }
            if includePanels && depth > 0 && (role == kAXStaticTextRole || role == kAXGroupRole || role == "AXText") {
                guard available(element) else { return nil }
                var names: CFArray?
                let result = AXUIElementCopyActionNames(element, &names)
                if result == .success {
                    if kind(role: role, depth: depth, actions: names as? [String] ?? []) == .panel { return .panel }
                } else if result == .cannotComplete || result == .invalidUIElement {
                    uncertain = true
                }
            }
            if depth < 3 && (depth == 0 || role == kAXGroupRole || role == kAXScrollAreaRole) {
                guard let children = (depth == 0 ? contentChildren : nil) ?? list(element, kAXChildrenAttribute)
                else { return nil }
                for child in children.prefix(16 - pending.count) { pending.append((child, depth + 1)) }
            }
        }
        return uncertain ? nil : Kind.none
    }
}

// Passive probes do not depend on a particular opener. Probe more often while
// the game is transitioning after an interaction, without querying other keys.
struct EditorSchedule {
    private var next = 0.0
    private var fastUntil = 0.0

    mutating func interaction(at now: Double) {
        next = min(next, now + 0.022)
        fastUntil = now + 0.85
    }

    mutating func due(at now: Double) -> Bool {
        guard now >= next else { return false }
        // Query only while no earlier probe is pending. A short window of
        // fast probes also covers the second F of the seated-chat shortcut.
        next = now + (now < fastUntil ? 0.024 : 0.32)
        return true
    }
}
