@main
enum DeliveryTests {
    static func main() {
        checkEscape()
        checkMenuKeys()
        checkActionBar()
        checkHeldZ()
        checkKeyTable()
        var d = Delivery()
        precondition(!d.drain(now: 0))
        precondition(!d.offer(dx: 0, dy: 0, now: 0))
        precondition(d.offer(dx: 1, dy: 1, now: 1))
        precondition(!d.drain(now: 1.002))
        precondition(!d.offer(dx: 1, dy: 0, now: 1.0039))
        precondition(d.offer(dx: 1, dy: 0, now: 1.004))
        precondition(!d.offer(dx: -1, dy: 0, now: 1.0059))
        precondition(d.offer(dx: -1, dy: 0, now: 1.006))
        precondition(!d.offer(dx: -1, dy: 1, now: 1.0065))
        precondition(!d.drain(now: 1.0069))
        precondition(d.drain(now: 1.007))
        precondition(!d.drain(now: 1.010))
        precondition(!d.offer(dx: -5, dy: -1, now: 1.010))
        d.reset()
        precondition(!d.drain(now: 1.011))
        precondition(d.offer(dx: 0, dy: 1, now: 1.011))
        precondition(d.offer(dx: 0, dy: -1, now: 1.013))
        d.reset()
        var last = -1.0
        for i in 0..<8000 {
            let t = Double(i) / 8000
            if d.offer(dx: i.isMultiple(of: 2) ? 1 : -1, dy: 0, now: t) {
                precondition(t - last >= 0.002 - 1e-9)
                last = t
            }
        }
        for rate in [125, 240, 1000, 8000] { simulate(rate: rate) }
        var stats = SendTimes()
        precondition(stats.summary.isEmpty)
        stats.receive(at: 1.0)
        stats.receive(at: 1.001)
        precondition(stats.pendingSince == 1.0)
        for n in 1...100 { stats.record(seconds: Double(n) * 0.001) }
        precondition(stats.summary.contains("50.50 ms") && stats.summary.contains("95.00 ms"))
        for _ in 0..<2048 { stats.record(seconds: 0.001) }
        precondition(stats.summary.contains("P95 1.00 ms"))
        stats.reset()
        precondition(stats.summary.isEmpty && stats.pendingSince == nil)
    }

    private static func checkKeyTable() {
        let menus: [UInt16: MenuButtons] = [3: .f, 5: .g, 6: .z, 8: .chat, 14: .actions]
        for key in UInt16(0)...127 {
            let buttons = MenuButtons.poll { $0 == key }
            precondition(buttons == (menus[key] ?? []))
            var scene = MenuKeys()
            let result = scene.sample(buttons: buttons, escape: key == 53, option: key == 58 || key == 61,
                                      now: 0, deferInteraction: true)
            let opensImmediately: [UInt16] = [6, 8, 14, 53, 58, 61]
            precondition(result == (opensImmediately.contains(key) ? .open : .none))
            if key == 3 || key == 5 { precondition(scene.edge == .interaction && !scene.menuOpen) }
        }
        var flash = ChatEditor()
        flash.detected(now: 0.00)
        flash.clicked(at: 0.002)
        precondition(flash.sample(enter: false, escape: false, now: 0.013) { false } == .none)
        precondition(flash.sample(enter: false, escape: false, now: 0.026) { false } == .closed)
        precondition(!flash.active)
        flash.detected(now: 1)
        flash.clicked(at: 1.002)
        for t in [1.013, 1.045, 1.080, 1.110] {
            precondition(flash.sample(enter: false, escape: false, now: t) { true } == .none && flash.active)
        }
        var chat = ChatEditor()
        precondition(chat.sample(enter: true, escape: false, now: 0) { false } == .started)
        precondition(chat.sample(enter: false, escape: false, now: 0.1) { false } == .none && chat.active)
        precondition(chat.sample(enter: false, escape: false, now: 0.3) { true } == .none && chat.active)
        precondition(chat.sample(enter: false, escape: false, now: 0.5) { nil } == .none && chat.active)
        precondition(chat.sample(enter: false, escape: true, now: 0.7) { false } == .none)
        precondition(chat.sample(enter: false, escape: false, now: 0.8) { false } == .none && chat.active)
        precondition(chat.sample(enter: false, escape: false, now: 0.9) { false } == .closed && !chat.active)
        precondition(chat.sample(enter: true, escape: false, now: 1) { true } == .started)
        _ = chat.sample(enter: false, escape: true, now: 1.1) { true }
        precondition(chat.sample(enter: false, escape: true, now: 1.7) { true } == .emergency && !chat.active)
        print("128 个虚拟键码的菜单分流和 Enter 输入保护检查通过")
    }

    private static func checkMenuKeys() {
        var keys = MenuKeys()
        func expect(_ t: Double, open: Bool = false, esc: Bool = false,
                    option: Bool = false, menu: Bool = false,
                    _ action: MenuKeys.Action = .none, line: UInt = #line) {
            let actual = keys.sample(buttons: open ? [.chat] : [], escape: esc, option: option, now: t)
            precondition(actual == action, "DeliveryTests.swift:\(line) — \(actual), expected \(action)")
            precondition(keys.menuOpen == menu, "DeliveryTests.swift:\(line) — menuOpen 应为 \(menu)")
        }

        // 聊天时重复键入不叠加菜单。
        for i in 0..<8 {
            let t = Double(i)
            expect(t, open: true, menu: true, .open)
            expect(t + 0.05, open: true, menu: true)
            expect(t + 0.1, menu: true)
            expect(t + 0.2, open: true, menu: true)
            expect(t + 0.3, menu: true)
            expect(t + 0.4, esc: true, menu: true)
            expect(t + 0.5, .resume)
            expect(t + 0.6)
        }
        expect(8, option: true, .open)
        expect(8.1, option: true)
        expect(8.2, .resume)
        // 视角中首次按 Esc 便打开，第二次松开才恢复。
        expect(9, esc: true, menu: true, .open)
        expect(9.1, esc: true, menu: true)
        expect(9.2, menu: true)
        expect(9.3, esc: true, menu: true)
        expect(9.4, .resume)

        // Option 期间 Esc 打开主菜单，松 Option 不能提前恢复。
        expect(10, option: true, .open)
        expect(10.1, esc: true, option: true, menu: true)
        expect(10.2, option: true, menu: true)
        expect(10.3, menu: true)
        expect(10.4, esc: true, menu: true)
        expect(10.5, .resume)
        // 打开字母菜单时已经按住 Option，关菜单后仍等 Option 松开。
        expect(11, option: true, .open)
        expect(11.1, open: true, option: true, menu: true)
        expect(11.2, esc: true, option: true, menu: true)
        expect(11.3, option: true)
        expect(11.4, .resume)
        expect(12, open: true, menu: true, .open)
        expect(12.1, option: true, menu: true)
        expect(12.2, menu: true)
        expect(12.3, esc: true, option: true, menu: true)
        expect(12.4, option: true)
        expect(12.5, .resume)
        expect(13, open: true, menu: true, .open)
        expect(13.1, open: true, esc: true, menu: true)
        expect(13.2, open: true, .resume)
        expect(13.3, open: true)
        expect(13.4)

        // 长按优先于菜单恢复，持续按住与松开均不得重复触发。
        expect(14, esc: true, menu: true, .open)
        expect(14.54, esc: true, menu: true)
        expect(14.55, esc: true, .release)
        expect(14.7, esc: true)
        expect(14.8)
        keys.reset()
        expect(15, open: true, menu: true, .open)
        expect(15.1, esc: true, option: true, menu: true)
        expect(15.7, esc: true, option: true, .release)
        expect(15.8, option: true)
        expect(15.9)

        // 新会话不继承菜单、Option、Esc 长按计时或松开事件。
        expect(16, open: true, menu: true, .open)
        expect(16.1, esc: true, option: true, menu: true)
        keys.reset()
        expect(16.7, esc: true, menu: true, .open)
        expect(16.8, menu: true)
        keys.reset()
        expect(17)
        expect(17.1, open: true, menu: true, .open)
        keys.reset()
        var clock = 20.0
        func press(_ buttons: MenuButtons, _ expectedDepth: Int, esc: Bool = false, limit: Int = .max,
                   line: UInt = #line) {
            clock += 0.04
            _ = keys.sample(buttons: buttons, escape: esc, option: false, now: clock, depthLimit: limit)
            precondition(keys.depth == expectedDepth, "嵌套菜单检查失败，行 \(line)")
        }
        press([.f], 1)
        press([.f], 1)
        press([.f, .g], 2)
        press([], 2)
        press([.g], 3)
        press([], 3, esc: true)
        press([], 2)
        press([], 2, esc: true)
        press([], 1)
        press([], 1, esc: true)
        press([], 0)
        press([.chat], 1)
        press([], 1)
        press([.f, .g], 1)
        press([], 1, esc: true)
        press([], 0)
        press([.z], 0)
        precondition(keys.zHeld)
        press([], 0)
        precondition(!keys.zHeld)
        press([.actions], 1)
        press([.f], 2, limit: 2)
        press([.g], 2, limit: 2)
        keys.reset()
        press([.f], 1, limit: 1)
        press([.g], 1, limit: 1)
        keys.reset()
        // F 仅触发附近互动。按键尚未抬起时不能再次打开菜单。
        press([.f], 1)
        precondition(keys.edge == .interaction)
        keys.reconcile(visible: false)
        press([.f], 0)
        precondition(keys.edge == .none)
        press([], 0)
        // 即使 F/G 叠加，实际画面也可以一次返回。
        press([.f], 1)
        press([.g], 2)
        press([], 2, esc: true)
        press([], 1)
        precondition(keys.edge == .pop)
        keys.reconcile(visible: false)
        press([], 0)
        // 从右上角进入设置的菜单也可能还要再返回一层。
        _ = keys.sample(buttons: [], escape: false, option: true, now: clock + 0.01)
        keys.reconcile(visible: true)
        press([], 1)
        press([], 1, esc: true)
        press([], 0)
        keys.reconcile(visible: true)
        press([.chat], 1)
        precondition(!keys.chatting)
        press([], 1, esc: true)
        press([], 0)
        precondition(keys.edge == .pop)
        press([.chat], 1)
        press([], 1, esc: true)
        press([], 0)
        precondition(keys.edge == .chatClosed)
        for buttons: MenuButtons in [[.f], [.g], [.f, .g]] {
            keys.reset()
            for i in 0...50 {
                let action = keys.sample(buttons: buttons, escape: false, option: false,
                                         now: Double(i) * 0.01, deferInteraction: true)
                precondition(action == .none && keys.depth == 0)
                precondition(keys.edge == (i == 0 ? .interaction : .none))
            }
            // A second key during recognition must see the actual game state.
            precondition(keys.sample(buttons: buttons, escape: true, option: false,
                                     now: 0.55, deferInteraction: true) == .open)
            precondition(keys.sample(buttons: [], escape: false, option: false,
                                     now: 0.6, deferInteraction: true) == .none && keys.depth == 1)
            keys.reset()
            _ = keys.sample(buttons: buttons, escape: false, option: false, now: 1, deferInteraction: true)
            keys.reconcile(visible: true)
            precondition(keys.menuOpen && !keys.actionsOpen)
            keys.reconcile(visible: false)
            precondition(keys.sample(buttons: buttons, escape: false, option: false,
                                     now: 1.5, deferInteraction: true) == .none && !keys.menuOpen)
        }
        print("普通互动保持视角，确认菜单后释放，互动中快速按 Esc 正常打开设置")
        print("C/Z/F/G、Option、Esc 主菜单切换与长按释放检查通过")
    }

    private static func checkHeldZ() {
        var count = 0
        for limit in [1, 2, Int.max] {
            for duration in [0.008, 0.12, 0.42, 1.0, 60.0] {
                for optionStart in [false, true] {
                    for optionEnd in [false, true] {
                        var keys = MenuKeys(), filter = ShortcutFilter()
                        func step(_ t: Double, _ z: Bool, _ option: Bool) -> MenuKeys.Action {
                            let buttons = filter.buttons(typing: false, modified: false, mouseF: false,
                                                         trackingZ: keys.zHeld) { $0 == 6 && z }
                            return keys.sample(buttons: buttons, escape: false, option: option, now: t,
                                               depthLimit: limit, deferInteraction: true)
                        }
                        precondition(step(0, false, optionStart) == (optionStart ? .open : .none))
                        precondition(step(1, true, optionStart) == (optionStart ? .none : .open))
                        precondition(keys.zHeld && !keys.menuOpen)
                        filter.protectHeld()
                        keys.reconcile(visible: false)
                        precondition(step(1 + duration * 0.5, true, optionEnd) == .none && keys.zHeld)
                        precondition(step(1 + duration, false, optionEnd) == (optionEnd ? .none : .resume))
                        precondition(!keys.zHeld && keys.depth == 0)
                        precondition(step(2 + duration, false, false) == (optionEnd ? .resume : .none))
                        precondition(step(3 + duration, true, false) == .open)
                        keys.reconcile(visible: true)
                        precondition(step(4 + duration, false, false) == .none && keys.menuOpen)
                        precondition(step(5 + duration, true, false) == .none && !keys.zHeld)
                        precondition(step(6 + duration, false, false) == .none && keys.depth == 1)
                        keys.reset()
                        precondition(!keys.zHeld && step(7 + duration, true, false) == .open)
                        _ = keys.sample(buttons: [.z], escape: true, option: false, now: 8 + duration)
                        precondition(keys.sample(buttons: [.z], escape: true, option: false, now: 9 + duration) == .release)
                        precondition(!keys.zHeld)
                        count += 1
                    }
                }
            }
        }
        print("Z 长短按、Option 交接、场景误判、其他面板和紧急释放通过 \(count) 组")
    }

    private static func checkActionBar() {
        var keys = MenuKeys()
        func expect(_ time: Double, _ buttons: MenuButtons, _ action: MenuKeys.Action, depth: Int,
                    escape: Bool = false, option: Bool = false, line: UInt = #line) {
            let result = keys.sample(buttons: buttons, escape: escape, option: option, now: time)
            precondition(result == action && keys.depth == depth, "动作栏状态检查失败，行 \(line)")
        }

        // E 立即释放光标，按住不重复打开。Esc 退出后，即使 E 仍按住也不应重新打开。
        expect(0, [.actions], .open, depth: 1)
        precondition(keys.edge == .shortcut && !keys.chatting)
        expect(0.7, [.actions], .none, depth: 1)
        precondition(keys.edge == .none)
        expect(0.8, [.actions], .none, depth: 1, escape: true)
        expect(0.9, [.actions], .resume, depth: 0)
        precondition(keys.edge == .pop)
        expect(1.0, [.actions], .none, depth: 0)
        expect(1.1, [], .none, depth: 0)

        // 松开后再按 E 才关闭动作栏。第二次按住也不能触发第三次切换。
        expect(1.2, [.actions], .open, depth: 1)
        expect(1.3, [.actions], .none, depth: 1)
        expect(1.4, [], .none, depth: 1)
        expect(1.5, [.actions], .resume, depth: 0)
        expect(1.6, [.actions], .none, depth: 0)
        expect(1.7, [], .none, depth: 0)

        // 动作栏打开后先松开 Option，不能抢回鼠标。
        expect(2, [], .open, depth: 0, option: true)
        expect(2.1, [.actions], .none, depth: 1, option: true)
        expect(2.2, [], .none, depth: 1)
        expect(2.3, [], .none, depth: 1, escape: true)
        expect(2.4, [], .resume, depth: 0)

        // 先退出动作栏，再松开 Option，此时才恢复视角。
        expect(3, [.actions], .open, depth: 1)
        expect(3.1, [], .none, depth: 1, option: true)
        expect(3.2, [], .none, depth: 1, escape: true, option: true)
        expect(3.3, [], .none, depth: 0, option: true)
        expect(3.4, [], .resume, depth: 0)

        // 聊天输入 E 不得触发动作栏、改变聊天状态或增加菜单层数。
        expect(4, [.chat], .open, depth: 1)
        expect(4.1, [], .none, depth: 1)
        expect(4.2, [.actions], .none, depth: 1)
        precondition(keys.chatting && keys.edge == .none)
        expect(4.3, [], .none, depth: 1, escape: true)
        expect(4.4, [], .resume, depth: 0)
        precondition(keys.edge == .chatClosed)
        print("E 动作栏立即释放、长按防重复、再次按 E 或 Esc 返回、Option 叠加及聊天输入检查通过")
    }

    private static func checkEscape() {
        var key = HoldEscape()
        // C 打开聊天时 Esc 为松开，轻点 Esc 关闭聊天，不累加多次短按。
        for n in 0..<12 {
            let t = Double(n) * 0.4
            precondition(!key.sample(down: false, at: t))
            precondition(!key.sample(down: true, at: t + 0.12))
            precondition(!key.sample(down: true, at: t + 0.23))
            precondition(!key.sample(down: false, at: t + 0.24))
        }
        precondition(!key.sample(down: true, at: 5))
        precondition(!key.sample(down: true, at: 5.549))
        precondition(key.sample(down: true, at: 5.55))
        precondition(!key.sample(down: true, at: 5.8))
        precondition(!key.sample(down: true, at: 8))
        precondition(!key.sample(down: false, at: 8.1))
        precondition(!key.sample(down: true, at: 9))
        precondition(key.sample(down: true, at: 9.6))

        key.reset()
        precondition(!key.sample(down: true, at: 10))
        precondition(!key.sample(down: true, at: 10.5))
        key.reset() // 丢失焦点，从新会话开始计时。
        precondition(!key.sample(down: true, at: 10.6))
        precondition(!key.sample(down: true, at: 11))
        precondition(key.sample(down: true, at: 11.2))

        key.reset()
        precondition(!key.sample(down: true, at: 20))
        precondition(!key.sample(down: true, at: 20.5))
        precondition(!key.sample(down: true, at: 20.2))
        precondition(!key.sample(down: true, at: 20.6))
        precondition(!key.sample(down: true, at: .nan))
        precondition(!key.sample(down: true, at: 20.9))
        precondition(!key.sample(down: true, at: 80))
        precondition(!key.sample(down: true, at: 80.5))
        precondition(key.sample(down: true, at: 80.6))
        print("Esc 短按、长按、跨会话与时钟不连续检查通过")
    }

    // 对同一秒内的每条报告，分别计算下一次 120 Hz 轮询和实际合并发送的等待时间。
    // 只测调度策略，不包含系统传输、游戏处理或屏幕显示耗时。
    private static func simulate(rate: Int) {
        var d = Delivery()
        var timer = 1
        var sent = 0, processed = 0
        var pending: [Double] = []
        var oldWait = 0.0, newWait = 0.0
        func record(_ time: Double) {
            precondition(!pending.isEmpty)
            for t in pending {
                precondition(time >= t && time - t < 0.0052)
                newWait += time - t
            }
            sent += 1
            processed += pending.count
            pending.removeAll(keepingCapacity: true)
        }
        func runTimer(until limit: Double) {
            while Double(timer) / 240 <= limit {
                let t = Double(timer) / 240
                if d.drain(now: t) { record(t) }
                timer += 1
            }
        }
        for i in 0..<rate {
            let t = Double(i) / Double(rate) + 0.000137
            runTimer(until: t)
            oldWait += (t * 120).rounded(.up) / 120 - t
            pending.append(t)
            if d.offer(dx: 1, dy: 0, now: t) { record(t) }
        }
        runTimer(until: 1.02)
        precondition(processed == rate && pending.isEmpty && newWait < oldWait)
        if rate <= 240 { precondition(sent == rate && newWait == 0) }
        else { precondition(sent <= 490) }
        func micros(_ seconds: Double) -> Int { Int((seconds * 1_000_000 / Double(rate)).rounded()) }
        print("\(rate) Hz，合并后 \(sent) 次发送，模拟平均等待 \(micros(oldWait)) → \(micros(newWait)) µs")
    }
}
