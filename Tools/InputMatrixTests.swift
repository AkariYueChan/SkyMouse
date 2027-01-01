// Exercise SkyMouse's production key routing and return policies entirely
// in memory. No hardware access or simulated events are used in this binary.
@main
enum InputMatrixTests {
    struct Sequence {
        var menu = MenuKeys()
        var editor = ChatEditor()
        var filter = ShortcutFilter()
        var clock = 0.0

        mutating func sample(key: UInt16?) {
            clock += 0.025
            let controls = ShortcutFilter.controls(modified: key == 58 || key == 61) { $0 == key }
            _ = editor.sample(enter: controls.enter, escape: controls.escape, now: clock) { true }
            let typing = editor.active || menu.chatting
            let buttons = filter.buttons(typing: typing, modified: false, mouseF: false) {
                precondition(!typing, "编辑时不应读取字母按键")
                return $0 == key
            }
            if editor.active { return }
            _ = menu.sample(buttons: buttons, escape: controls.escape, option: key == 58 || key == 61,
                            now: clock, depthLimit: 2, deferInteraction: true)
        }

        mutating func tap(_ code: UInt16) {
            sample(key: code)
            sample(key: code)
            if !editor.active { precondition(menu.edge == .none, "按住不应重复触发") }
            sample(key: nil)
            sample(key: nil)
        }
    }

    // Reference model for discrete taps with no contextual item nearby.
    // Text editors are left open until the separate editor-dismissal tests.
    struct Expected {
        var depth = 0, chat = false, actions = false, editing = false
        mutating func press(_ key: UInt16) {
            if editing { return }
            if key == 36 || key == 76 { editing = true; return }
            if key == 53 {
                depth = depth == 0 ? 1 : depth - 1
                chat = false
                if depth == 0 { actions = false }
            } else if !chat {
                switch key {
                case 8 where depth == 0: depth = 1; chat = true
                case 6: break // The tap has already released the quick menu.
                case 14 where depth == 0: depth = 1; actions = true
                case 14 where depth == 1 && actions: depth = 0; actions = false
                case 3, 5: if depth == 1 { depth = 2 }
                default: break
                }
            }
        }
        func matches(_ state: Sequence) -> Bool {
            !state.menu.zHeld && editing == state.editor.active && depth == state.menu.depth &&
                actions == state.menu.actionsOpen && chat == state.menu.chatting
        }
    }

    static func triples() {
        var count = 0
        let keys = UInt16(0)...127
        for a in keys {
            var first = Sequence(), model = Expected()
            first.tap(a); model.press(a)
            precondition(model.matches(first), "单键 \(a)")
            for b in keys {
                var second = first, pair = model
                second.tap(b); pair.press(b)
                precondition(pair.matches(second), "双键 \(a) → \(b)")
                for c in keys {
                    var third = second, expected = pair
                    third.tap(c); expected.press(c)
                    precondition(expected.matches(third), "三键 \(a) → \(b) → \(c)")
                    count += 1
                }
            }
        }
        print("0–127 键码单键 128 组、双键 16,384 组、有序三键 \(count) 组及按住防重复通过")
    }

    // All possible transitions among the five panel keys, Esc, Return,
    // temporary cursor, and the left mouse button, including rolled chords.
    static func simultaneous() {
        var count = 0
        for first in 0..<512 {
            for second in 0..<512 {
                var menu = MenuKeys(), filter = ShortcutFilter(), editor = ChatEditor()
                var time = 0.0, hadCursor = false
                for bits in [first, second, 0] {
                    time += 0.030
                    let mouse = bits & 256 != 0, option = bits & 128 != 0
                    let enter = bits & 64 != 0, escape = bits & 32 != 0
                    let controls = ShortcutFilter.controls(modified: option) {
                        ($0 == 53 && escape) || ($0 == 36 && enter)
                    }
                    _ = editor.sample(enter: controls.enter, escape: controls.escape, now: time) { true }
                    let typing = editor.active || menu.chatting
                    let buttons = filter.buttons(typing: typing, modified: false, mouseF: mouse, trackingZ: menu.zHeld) { k in
                        precondition(!typing)
                        switch k {
                        case 8: return bits & 1 != 0
                        case 6: return bits & 2 != 0
                        case 3: return bits & 4 != 0
                        case 5: return bits & 8 != 0
                        case 14: return bits & 16 != 0
                        default: preconditionFailure("额外采集按键")
                        }
                    }
                    if typing { precondition(buttons.isEmpty) }
                    if editor.active { continue }
                    let action = menu.sample(buttons: buttons, escape: controls.escape, option: option,
                                             now: time, depthLimit: 2, deferInteraction: true)
                    let needsCursor = option || menu.menuOpen || menu.zHeld
                    precondition(!menu.zHeld || bits & 2 != 0)
                    precondition((0...2).contains(menu.depth))
                    precondition(!menu.chatting || (menu.menuOpen && !menu.actionsOpen))
                    precondition(!menu.actionsOpen || menu.menuOpen)
                    let expected: MenuKeys.Action = needsCursor == hadCursor ? .none : (needsCursor ? .open : .resume)
                    precondition(expected == action, "组合 \(first) → \(second) 光标开关不一致")
                    hadCursor = needsCursor
                }
                count += 1
            }
        }
        print("9 项输入所有按住、叠加与松开状态之间的 \(count) 组切换通过")
    }

    static func chatAfterInteraction() {
        // A repeated F, a mouse click, G, a chord, and unrelated actions can
        // all lead to different outcomes depending on the actual game state.
        var count = 0
        for key in UInt16(0)...127 {
            for next in UInt16(0)...127 {
                var sequence = Sequence()
                sequence.tap(key)
                sequence.tap(next)
                sequence.editor.detected(now: sequence.clock)
                let t = sequence.clock
                var queryCount = 0
                for time in [t + 0.12, t + 0.26, t + 0.41] {
                    let response = sequence.editor.sample(enter: false, escape: false, now: time) {
                        queryCount += 1
                        if queryCount == 1 { return false }
                        if queryCount == 2 { return nil }
                        return true
                    }
                    precondition(response == .none && sequence.editor.active)
                    let typing = sequence.filter.buttons(typing: sequence.editor.active, modified: false,
                                                         mouseF: true) { _ in preconditionFailure("误读聊天") }
                    precondition(typing.isEmpty)
                }
                precondition(sequence.editor.sample(enter: false, escape: false, now: t + 0.61) { false } == .none)
                precondition(sequence.editor.sample(enter: false, escape: false, now: t + 0.68) { false } == .closed)
                precondition(!sequence.editor.active)
                count += 1
            }
        }
        for opening in [ReturnPolicy.Reason.interaction, .watch, .activation, .optionClick] {
            var panel = ReturnPolicy(opening, expectedMenu: false)
            let first = panel.evaluate(.chat, elapsed: 0.11)
            if first != .keep {
                guard case .retry = first else { preconditionFailure() }
                precondition(panel.evaluate(.chat, elapsed: 0.21) == .keep)
            }
            var menu = MenuKeys()
            menu.reconcile(visible: true, chat: true)
            for mask in UInt8(0)...31 {
                _ = menu.sample(buttons: MenuButtons(rawValue: mask), escape: false, option: false,
                                now: Double(mask) * 0.1, depthLimit: 2, deferInteraction: true)
                precondition(menu.chatting && !menu.actionsOpen && menu.depth == 1 && menu.edge == .none)
            }
            _ = menu.sample(buttons: [], escape: true, option: false, now: 4)
            precondition(menu.sample(buttons: [], escape: false, option: false, now: 4.04) == .resume)
            precondition(!menu.menuOpen)
        }
        print("任意有序双键后出现输入控件、误报消失、缺帧和正常退出通过 \(count) 组")
    }

    static func physicalAndMouse() {
        var count = 0
        for key in UInt16(0)...127 {
            for usage in [UInt32(1), 2] {
                let allowed = ShortcutFilter.permitsMouseKey(usage: usage, hardware: { $0 == key }, session: { $0 == key })
                let blocking: [UInt16] = [6, 8, 14, 36, 53, 76, usage == 1 ? 3 : 12]
                precondition(allowed == !blocking.contains(key))
                count += 1
            }
        }
        for previous in [UInt16(3), 5, 6, 8, 14] {
            for fresh in [UInt16(3), 5, 6, 8, 14] where previous != fresh {
                var filter = ShortcutFilter()
                filter.protectHeld()
                precondition(filter.buttons(typing: false, modified: false, mouseF: false) { $0 == previous }.isEmpty)
                let result = filter.buttons(typing: false, modified: false, mouseF: false) {
                    $0 == previous || $0 == fresh
                }
                precondition(result == MenuButtons.poll { $0 == fresh })
                _ = filter.buttons(typing: false, modified: false, mouseF: false) { _ in false }
                precondition(!filter.buttons(typing: false, modified: false, mouseF: false) { $0 == previous }.isEmpty)
            }
        }
        print("左右键与物理按键冲突检查 \(count) 组、退出后按住旧键再按新键 20 组通过")
    }

    static func contextualChat() {
        var count = 0
        for initial in [3, 5, 1000] { // 1000 represents mouse F, not a hardware key.
            for second in [3, 5, 1000] {
                for heldMouse in 0...3 {
                    for modifier in [false, true] {
                        for delayed in [false, true] {
                            var menu = MenuKeys(), filter = ShortcutFilter(), editor = ChatEditor()
                            var mouse = ButtonKeys()
                            var now = 0.0
                            for key in [initial, second] {
                                let buttons = filter.buttons(typing: false, modified: false, mouseF: key == 1000) {
                                    Int($0) == key
                                }
                                let action = menu.sample(buttons: buttons, escape: false, option: false, now: now,
                                                         depthLimit: 2, deferInteraction: true)
                                precondition(menu.edge == .interaction && !menu.menuOpen && action == .none)
                                now += 0.05
                                _ = menu.sample(buttons: [], escape: false, option: false, now: now, deferInteraction: true)
                                now += delayed ? 1.2 : 0.05
                            }
                            if heldMouse & 1 != 0 { _ = mouse.update(usage: 1, down: true) }
                            if heldMouse & 2 != 0 { _ = mouse.update(usage: 2, down: true) }
                            var panel = ReturnPolicy(delayed ? .watch : .interaction, expectedMenu: false)
                            guard case .retry = panel.evaluate(.chat, elapsed: 0.1) else { preconditionFailure() }
                            precondition(panel.evaluate(.chat, elapsed: 0.18) == .keep)
                            menu.reconcile(visible: true, chat: true)
                            editor.detected(now: now)
                            let releases = mouse.releaseAll()
                            precondition(releases.count == heldMouse.nonzeroBitCount && releases.allSatisfy { !$0.down })
                            precondition(mouse.releaseAll().isEmpty && !mouse.fDown)
                            _ = editor.sample(enter: false, escape: true, now: now + 0.3) { true }
                            _ = editor.sample(enter: false, escape: false, now: now + 0.4) { false }
                            precondition(editor.active)
                            precondition(editor.sample(enter: false, escape: false, now: now + 0.5) { false } == .closed)
                            menu.reset()
                            _ = menu.sample(buttons: [], escape: false, option: modifier, now: now + 0.51)
                            var check = ReturnPolicy(.editorClosed, expectedMenu: false, protectChat: true)
                            precondition(check.evaluate(.play, elapsed: 0.01) != .resume)
                            precondition(check.evaluate(.play, elapsed: 0.09) == .resume)
                            menu.reconcile(visible: false)
                            let release = menu.sample(buttons: [], escape: false, option: false, now: now + 0.6)
                            precondition(release == (modifier ? .resume : .none))
                            count += 1
                        }
                    }
                }
            }
        }
        print("F、G、左键交替进入聊天、延迟出现、双键按住、Option 与退出通过 \(count) 组")
    }

    static func main() {
        triples()
        simultaneous()
        chatAfterInteraction()
        physicalAndMouse()
        contextualChat()
    }
}
