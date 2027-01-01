import Foundation

@main
enum LivePanelTests {
    private struct Session {
        var time = 0.0
        var policy = LivePanels()
        mutating func send(_ cue: MenuCue, gap: Double = 1.0 / 60) -> LivePanels.Change {
            time += gap
            return policy.observe(cue, at: time, now: time + 0.004)
        }
        mutating func open(_ kind: MenuCue, interval: Double = 1.0 / 60) {
            precondition(send(kind, gap: interval) == .none)
            let first = time
            precondition(send(kind, gap: interval) == .opened(kind, first))
        }
        mutating func close(_ kind: MenuCue) {
            precondition(send(.play) == .none)
            let first = time
            precondition(send(.play) == .closed(kind, first))
            precondition(policy.active == nil)
        }
    }
    static func checkClickTransition() {
        var count = 0
        for fps in [24, 30, 60, 90, 120] {
            for ms in stride(from: 0, through: 400, by: 5) {
                var fence = MenuClick()
                fence.down(inMenu: true, panel: .menu, at: 0)
                fence.up(at: 0.25)
                var scene = Session()
                scene.time = 0.25
                let gap = 1.0 / Double(fps)
                while scene.time < 0.25 + Double(ms) / 1000 {
                    _ = scene.send(.play, gap: gap)
                    precondition(fence.beforeLock(at: scene.time - gap) == .wait)
                }
                _ = scene.send(.dialog, gap: gap)
                _ = scene.send(.dialog, gap: gap)
                precondition(scene.policy.active == .dialog)
                fence.reset()
                scene.close(.dialog)
                precondition(fence.beforeLock(at: scene.time) == .normal)
                count += 1
            }
        }
        var m = MenuClick()
        for cue in [MenuCue.friends, .chat, .actions, .dialog] {
            m.down(inMenu: true, panel: cue, at: 0)
            precondition(m.beforeLock(at: 0.001) == .normal)
        }
        m.down(inMenu: false, panel: nil, at: 1)
        precondition(m.beforeLock(at: 1) == .normal)
        m.down(inMenu: true, panel: nil, at: 2)
        m.up(at: 2.6)
        precondition(m.beforeLock(at: 3.0) == .wait)
        precondition(m.beforeLock(at: 3.03) == .check)
        precondition(m.beforeLock(at: 3.04) == .normal)
        m.down(inMenu: true, panel: .menu, at: 4)
        m.reset()
        m.up(at: 4.01)
        precondition(m.beforeLock(at: 4.02) == .normal)
        for i in 0..<420 {
            var closet = MenuClick()
            let t = Double(i)/1000
            precondition(closet.beforeLock(at: t) == .normal)
            closet.down(inMenu: true, panel: .menu, at: 0)
            closet.up(at: 0)
            precondition(closet.beforeLock(at: t, walking: true) == .check)
            precondition(closet.beforeLock(at: t + 0.002) == .normal)
        }
        print("衣柜无点击离开与刚点击后走出范围，420 个时间点均无需等待菜单保护期结束")
        print("普通菜单点击、短暂回到场景再弹确认框通过 \(count) 组，另检查长按、Esc 和无需等待的面板")
    }
    private static func checkWorldMenu() {
        var quick = LivePanels()
        quick.action(at: 1, interaction: true)
        precondition(quick.observe(.menu, at: 0.998, now: 1.002) == .none)
        precondition(quick.observe(.menu, at: 1.015, now: 1.019) == .none)
        precondition(quick.observe(.menu, at: 1.026, now: 1.030) == .none)
        quick.action(at: 1.031, interaction: true)
        quick.action(at: 1.032, interaction: true)
        precondition(quick.observe(.menu, at: 1.033, now: 1.037) == .opened(.menu, 1.015))
        precondition(quick.observe(.play, at: 1.050, now: 1.054) == .none)
        precondition(quick.observe(.play, at: 1.066, now: 1.070) == .closed(.menu, 1.050))

        var expiredPress = LivePanels()
        expiredPress.action(at: 1, interaction: true)
        precondition(expiredPress.observe(.menu, at: 1.8, now: 1.801) == .none)
        expiredPress.action(at: 1.81, interaction: true)
        precondition(expiredPress.observe(.menu, at: 1.82, now: 1.821) == .none)
        precondition(expiredPress.observe(.menu, at: 1.84, now: 1.841) == .opened(.menu, 1.82))

        for cause in 0..<5 {
            var p = LivePanels()
            p.action(at: 1, interaction: cause != 0)
            let first = cause == 1 ? 1.495 : 1.02
            if cause == 2 { p.reframe(at: 1.01) }
            if cause == 3 { p.clear() }
            if cause == 4 { p.action(at: 1.01) }
            precondition(p.observe(.menu, at: first, now: first + 0.004) == .none)
            precondition(p.observe(.menu, at: first + 0.016, now: first + 0.020) == .none)
            precondition(p.observe(.menu, at: first + 0.051, now: first + 0.055) == .opened(.menu, first))
        }
        for hz in [24, 30, 60, 90, 120] {
            let period = 1.0 / Double(hz)
            for feedback in [MenuCue.play, .menu, .uncertain] {
                var p = LivePanels()
                for i in 0..<100 {
                    let t = Double(i)
                    p.action(at: t, interaction: true)
                    precondition(p.observe(feedback, at: t+period, now: t+period+0.004) == .none)
                    p.action(at: t+period+0.005, interaction: true)
                    for j in 2...4 {
                        let stamp = t + Double(j)*period
                        let change = p.observe(.play, at: stamp, now: stamp+0.004)
                        if case .opened = change { preconditionFailure("普通互动错误释放") }
                        precondition(p.active == nil)
                    }
                }
            }
        }

        // Same simulated frame delivery, comparing the original passive
        // confirmation window with the F/G path at each transition phase.
        let period = 1.0 / 60.0
        for interaction in [false, true] {
            var delays = [Double]()
            for tick in 0..<1000 {
                var p = LivePanels()
                p.action(at: 0, interaction: interaction)
                for frame in 0..<8 {
                    let stamp = (Double(tick)/1000 + Double(frame)) * period
                    let now = stamp + 0.004
                    if case .opened(.menu, _) = p.observe(.menu, at: stamp, now: now) {
                        precondition(frame >= 1 && (!interaction || frame == 1))
                        delays.append(now*1000)
                        break
                    }
                }
            }
            precondition(delays.count == 1000)
            delays.sort()
            if interaction { precondition(delays.last! < 38) }
            let stats = [delays[499], delays[949], delays[999]].map { String(format: "%.1f", $0) }
            print("普通菜单\(interaction ? " F/G" : "被动")确认，模拟 60 Hz 及 4 ms 传递识别，1000 次中位/P95/最大 \(stats.joined(separator: "/")) ms")
        }
        print("F/G 连按、单帧反馈、时效、跨窗和 1500 组普通互动检查通过")
    }

    static func main() {
        checkWorldMenu()
        checkClickTransition()
        let panels: [MenuCue] = [.friends, .dialog, .chat, .actions]
        let allCues: [MenuCue] = panels + [.menu, .play, .uncertain]
        for cue in allCues {
            for held in [false, true] {
                for fading in [false, true] {
                    for other in [false, true] {
                        let transient = LivePanels.isQuickMenu(cue, held: held, fading: fading, otherMenu: other)
                        let keep = !held && !fading || other || [.dialog, .friends, .play, .uncertain, .chat].contains(cue)
                        precondition(transient == !keep)
                    }
                }
            }
        }
        print("Z 菜单出现、消失与其他菜单重叠的 56 组画面提示通过")
        var count = 0
        for first in panels {
            for second in panels {
                for wait in 0...120 {
                    for flash in allCues {
                        var run = Session()
                        run.open(first)
                        for _ in 0..<wait { precondition(run.send(first) == .none) }
                        // Clicking a gift or accepting an action may redraw a
                        // single frame. Only an actual change may release it.
                        precondition(run.send(flash) == .none)
                        precondition(run.send(first) == .none)
                        precondition(run.policy.active == first)
                        if first != second { run.open(second) }
                        run.close(second)
                        run.open(first)
                        run.close(first)
                        count += 1
                    }
                }
            }
        }
        print("好友动作、接受后自动关闭、菜单保留、嵌套弹窗与聊天切换通过 \(count) 组")
        for key in panels {
            var run = Session()
            precondition(run.send(key) == .none)
            precondition(run.policy.observe(key, at: run.time, now: run.time) == .none)
            precondition(run.policy.observe(key, at: run.time - 0.01, now: run.time) == .none)
            precondition(run.policy.observe(key, at: run.time + 0.01, now: run.time + 0.3) == .none)
            precondition(run.policy.observe(key, at: .nan, now: .nan) == .none)
            precondition(run.send(key, gap: 0.2) == .none)
            let first = run.time
            precondition(run.send(key) == .opened(key, first))
            for _ in 0..<60 { precondition(run.send(.uncertain) == .none) }
            precondition(run.send(.play) == .none)
            precondition(run.send(.play, gap: 0.2) == .none)
            precondition(run.policy.active == key)
            run.policy.clear()
            for _ in 0..<3 { precondition(run.send(.play) == .none) }
        }
        var world = Session()
        for _ in 0..<500 {
            for cue in [MenuCue.menu, .play, .friends, .uncertain, .dialog, .chat, .actions, .play] {
                precondition(world.send(cue) == .none)
            }
        }
        print("掉帧、过期、乱序、切出、普通场景和单帧误报检查通过")
        for cue in allCues {
            for first in [Bool?.none, true, false] {
                for second in [Bool?.none, true, false] {
                    var fast = LivePanels()
                    fast.action(at: 0.96)
                    let one = fast.observe(cue, at: 1, now: 1.004, control: first, friendKeys: cue == .friends)
                    let opening = cue == .friends && first == true
                    precondition(one == (opening ? .opened(.friends, 1) : .none))
                    let two = fast.observe(.play, at: 1.033, now: 1.037, control: second)
                    precondition(two == (opening && second == false ? .closed(.friends, 1.033) : .none))
                }
            }
        }
        print("好友栏图形与控件交叉确认、缺失及其他面板隔离通过 \(allCues.count * 9) 项")
        for step in 0...100 {
            var passive = LivePanels()
            passive.action(at: 0.2)
            let time = 1 + Double(step)*0.01
            // A single frame of an unrelated vertical edge should be inert
            // even in the presence of a passive Cancel label.
            precondition(passive.observe(.friends, at: time, now: time+0.004, control: true) == .none)
            precondition(passive.observe(.play, at: time+0.016, now: time+0.02, control: true) == .none)
            precondition(passive.active == nil)
            // A real panel that appears without a recent local click is
            // accepted on the next fresh display frame.
            precondition(passive.observe(.friends, at: time+0.032, now: time+0.036, control: true) == .none)
            precondition(passive.observe(.friends, at: time+0.048, now: time+0.052, control: true)
                         == .opened(.friends,time+0.032))
            precondition(passive.observe(.play, at: time+0.064, now: time+0.068, control: false)
                         == .closed(.friends,time+0.064))
        }
        print("被动控件和单帧干扰、无点击自动开关好友栏通过 101 组")
        var mixed = 0
        for hz in [30, 60, 90, 120] {
            let period = 1 / Double(hz)
            for sample in 0...100 {
                let t = 1.0 + Double(sample) / 200
                for persists in [true, false] {
                    var marks = LivePanels()
                    marks.action(at: 1)
                    precondition(!marks.checkFriendControl(at: t, friendKeys: false))
                    precondition(marks.checkFriendControl(at: t, friendKeys: true))
                    precondition(marks.observe(.friends, at: t, now: t+0.003, control: true) == .none)
                    let next = t + period
                    precondition(marks.checkFriendControl(at: next, friendKeys: false))
                    let change = marks.observe(persists ? .friends : .play, at: next, now: next+0.003, control: true)
                    if persists {
                        precondition(change == .opened(.friends, t))
                        precondition(marks.active == .friends)
                    } else {
                        precondition(change == .none && marks.active == nil)
                    }
                    mixed += 1
                }
            }
        }
        print("点击后场景亮边、被动取消标签与持续旧版好友栏对照通过 \(mixed) 组")
        var moves = 0
        for menu in panels {
            for hint in allCues {
                for hz in [30, 60, 90, 120] {
                    let dt = 1 / Double(hz)
                    var run = Session()
                    run.open(menu, interval: dt)
                    run.policy.action(at: run.time)
                    precondition(run.send(hint, gap: dt) == .none)
                    let moved = run.time + 0.005
                    run.policy.reframe(at: moved)
                    precondition(run.policy.active == menu)
                    precondition(run.policy.observe(.play, at: moved-0.001, now: moved+0.001) == .none)
                    precondition(!run.policy.checkFriendControl(at: moved+0.002, friendKeys: true))
                    run.time = moved
                    // A pre-resize wing must not supply half a close.
                    run.close(menu)
                    var fresh = LivePanels()
                    fresh.action(at: 1)
                    precondition(fresh.observe(menu, at: 1.01, now: 1.012) == .none)
                    fresh.reframe(at: 1.015)
                    precondition(fresh.observe(menu, at: 1.03, now: 1.035, control: true, friendKeys: true) == .none)
                    precondition(fresh.active == nil)
                    moves += 1
                }
            }
        }
        print("菜单打开期间移动或缩放窗口、旧帧迟到和临时提示失效通过 \(moves) 组")
        var flickers = 0
        for fps in [24, 30, 60, 90, 120] {
            let gap = 1.0 / Double(fps)
            for kind in panels + [.menu] {
                for i in 0..<100 {
                    // The old result arrived after the click but describes
                    // the UI before it. Even a native Cancel cannot revive it.
                    var tracker = LivePanels()
                    let click = 3.0 + Double(i) / 1000
                    tracker.action(at: click)
                    precondition(tracker.observe(.friends, at: click - 0.001, now: click+0.002, control: true) == .none)
                    precondition(tracker.observe(kind, at: click+gap, now: click+gap+0.003) == .none)
                    if i % 2 == 0 { tracker.action(at: click+gap+0.002) }
                    let firstWorld = click+2*gap
                    precondition(tracker.observe(.play, at: firstWorld, now: firstWorld+0.003) == .none)
                    precondition(tracker.observe(.play, at: click+3*gap, now: click+3*gap+0.003) == .closed(kind, firstWorld))
                    precondition(tracker.active == nil)
                    precondition(tracker.observe(.play, at: click+4*gap, now: click+4*gap+0.003) == .none)
                    flickers += 1
                }
            }
        }
        print("点击闪退、跨按下与抬起、旧画面迟到、正常场景回收通过 \(flickers) 组")
        // Phase of a UI transition is varied across an entire frame period.
        // Simulated 4 ms delivery + matching time. No HID or rendering here.
        for fps in [120, 60, 30] {
            let period = 1.0 / Double(fps)
            var delays = [Double]()
            for tick in 0..<1000 {
                for cue in panels {
                    var run = Session()
                    let phase = period * Double(tick) / 1000
                    run.time = phase
                    run.open(cue, interval: period)
                    delays.append(1000 * (run.time - period + 0.004))
                    let before = run.time
                    precondition(run.send(.play, gap: period) == .none)
                    guard case .closed = run.send(.play, gap: period) else { preconditionFailure() }
                    delays.append(1000 * (run.time - before - period + phase + 0.004))
                }
            }
            delays.sort()
            let stats = [delays[delays.count/2-1], delays[delays.count*95/100-1], delays.last!].map { String(format: "%.1f", $0) }
            if fps >= 60 { precondition(delays.last! < 38) }
            print("\(fps) 帧/秒、传递和识别设为 4 ms，\(delays.count) 次开关模拟中位/P95/最大 \(stats.joined(separator: "/")) ms")
        }
    }
}
