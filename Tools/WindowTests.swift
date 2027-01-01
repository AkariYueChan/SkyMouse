import AppKit

// 仅传入自建窗口字典，不读取系统窗口，也不发送输入事件。
@main
enum WindowTests {
    // Keep the real ScrollOutput implementation under test. Nothing is posted.
    static func checkWheelPackets() {
        let out = ScrollOutput()
        let point = CGPoint(x: 542.5, y: 303.75)
        var count = 0
        let fields: [CGEventField] = [.scrollWheelEventDeltaAxis1,.scrollWheelEventDeltaAxis2,
          .scrollWheelEventPointDeltaAxis1,.scrollWheelEventPointDeltaAxis2,.scrollWheelEventFixedPtDeltaAxis1,
          .scrollWheelEventFixedPtDeltaAxis2,.scrollWheelEventIsContinuous,.scrollWheelEventScrollPhase,
          .scrollWheelEventMomentumPhase]
        for i in 1...40 {
            for raw in [-3,-2,-1,1,2,3] {
                for flip in [true,false] {
                    let pulse = Pulse(x:0,y:Int32(i * raw * (flip ? -1:1)),phase:.began)
                    let basis = out.event(pulse, at:point, independent:true)!
                    let normal = out.event(pulse, at:point)!
                    precondition(NSEvent(cgEvent:normal)?.phase == .began)
                    for route in [ZoomRoute.pixel,.pixelSystem] {
                        let wheel = out.wheel(raw,pixels:i,reverse:flip,route:route,at:point)!
                        let ns = NSEvent(cgEvent:wheel)!
                        precondition(ns.phase.isEmpty && ns.momentumPhase.isEmpty && ns.type == .scrollWheel)
                        precondition(ns.hasPreciseScrollingDeltas && ns.scrollingDeltaX == 0 && ns.scrollingDeltaY == CGFloat(pulse.y))
                        precondition(wheel.flags.isEmpty && wheel.location == point && wheel.getIntegerValueField(.scrollWheelEventScrollCount) == (route == .pixel ? 1:0))
                        for f in fields { precondition(wheel.getDoubleValueField(f) == basis.getDoubleValueField(f)) }
                        count += 1
                    }
                }
            }
        }
        print("AppKit 纵向像素滚动逐字段对照 \(count) 组通过，所有转向均含手势阶段")
        for route in ZoomRoute.allCases where !route.pixelBased {
            precondition(out.wheel(1, pixels: 10, reverse: false, route: route, at: point) == nil)
        }
        precondition(out.wheel(0, pixels: 10, reverse: true, route: .pixel, at: point) == nil)
        precondition(out.wheel(1, pixels: 10, reverse: true, route: .pixel, at: CGPoint(x: Double.nan,y: 0)) == nil)
    }

    // Exercise the actual window stability filter and event constructors.
    // No AX reads, cursor movement, HID opens or event posting in these tests.
    static func checkWindowTransitions() {
        let pid: pid_t = 2026
        let normal = CGRect(x: 56, y: 48, width: 1164, height: 755)
        let small = CGRect(x: 24, y: 72, width: 480, height: 320)
        let maximized = CGRect(x: 0, y: 38, width: 1512, height: 900)
        let full = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let otherDisplay = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let original = PlayWindow(pid: pid, number: 101, rect: normal)
        let replacement = PlayWindow(pid: pid, number: 102, rect: full)
        let foreign = PlayWindow(pid: pid + 1, number: 102, rect: full)
        var pairs = 0
        for newID in [false, true] {
            var old = original
            for rect in [maximized, normal, full, small, full, otherDisplay, normal] {
                let next = PlayWindow(pid: pid, number: old.number + (newID ? 1 : 0), rect: rect)
                let stamp = GameFrame.Stamp(window: old, created: 1)
                precondition(!stamp.usable(for: next, now: 1.05))
                var change = WindowTransition(from: old, at: 1)
                precondition(!change.sample(nil, at: 1, usable: false))
                precondition(!change.sample(next, at: 1.01, usable: true))
                precondition(!change.sample(next, at: 1.02, usable: true))
                precondition(change.sample(next, at: 1.03, usable: true))
                for mode in GesturePlacement.allCases {
                    let before = old.placing(mode, usable: { _ in true })
                    let after = next.placing(mode, usable: { _ in true })
                    precondition(after.anchor != before.anchor && after.inContent(after.anchor))
                    precondition(mode == .original || after.anchor.x <= after.rect.midX)
                    for route in ZoomRoute.allCases {
                        checkReboundInput(old: before, next: after, route: route)
                        pairs += 1
                    }
                }
                old = next
            }
        }
        print("窗口缩放、最大化、全屏往复和跨屏重建通过 \(pairs) 组转向、滚轮及新锚点构造检查")

        // Any interruption must invalidate the first observation, even if
        // the replacement has the same window number or exact same bounds.
        let interruptions: [(PlayWindow?, Bool)] = [
            (nil, true), (replacement, false), (foreign, true),
            (PlayWindow(pid: pid, number: 101, rect: full), true),
            (PlayWindow(pid: pid, number: 102, rect: full.offsetBy(dx: 1, dy: 0)), true),
            (PlayWindow(pid: pid, number: 102, rect: maximized), true)
        ]
        for (window, usable) in interruptions {
            var change = WindowTransition(from: original, at: 0)
            precondition(!change.sample(replacement, at: 0, usable: true))
            precondition(!change.sample(window, at: 0.02, usable: usable))
            precondition(!change.sample(replacement, at: 0.04, usable: true))
            precondition(change.sample(replacement, at: 0.06, usable: true))
        }
        // Resize cancelled midway, then a long miss while switching Spaces.
        var cancelled = WindowTransition(from: original, at: 1)
        precondition(!cancelled.sample(replacement, at: 1, usable: true))
        precondition(!cancelled.sample(original, at: 1.02, usable: true))
        precondition(cancelled.sample(original, at: 1.04, usable: true))
        var delayed = WindowTransition(from: original, at: 1)
        for now in [1.0, 2.5, 7.0, 31.0] {
            precondition(!delayed.sample(nil, at: now, usable: false))
            let interval = delayed.interval(at: now)
            precondition(interval > 0 && interval <= 0.25)
        }
        precondition(!delayed.sample(replacement, at: 31.1, usable: true))
        precondition(!delayed.sample(replacement, at: 31.3, usable: true))
        let retry = delayed.interval(at: 31.3)
        precondition(retry < 0.05 && delayed.sample(replacement, at: 31.3 + retry, usable: true))

        var entry = AutoEntry(), keys = MenuKeys()
        entry.visit(pid)
        let token = entry.schedule()!
        precondition(entry.ready(token))
        entry.started()
        _ = keys.sample(buttons: [], escape: true, option: false, now: 1)
        precondition(keys.sample(buttons: [], escape: true, option: false, now: 1.56) == .release)
        for window in [replacement, original, replacement] {
            entry.visit(window.pid)
            precondition(entry.schedule() == nil)
        }
        print("暂时无窗、遮挡或拖动、异进程、更换编号、取消缩放、延迟恢复及 Esc 主动释放检查通过")
    }

    private static func checkReboundInput(old: PlayWindow, next: PlayWindow, route: ZoomRoute) {
        let out = ScrollOutput()
        var motion = Motion(), camera = GestureChannel(), gate = RefreshGate()
        var classic = ClassicZoom(), smooth = Zoom(), isolated = PreviewWheel()
        for (window, direction) in [(old, 1), (next, -1)] {
            let point = window.anchor
            func check(_ event: CGEvent) -> NSEvent {
                precondition(abs(event.location.x - point.x) < 0.001 &&
                             abs(event.location.y - point.y) < 0.001)
                return NSEvent(cgEvent: event)!
            }
            precondition(gate.offer(at: 1))
            motion.add(dx: Double(direction), dy: 0)
            let first = motion.tick(now: 1)
            precondition(first.count == 1 && first[0].phase == .began)
            let turn = camera.turn(first[0], independent: false)
            precondition(turn == [.turn(first[0])])
            camera.posted(turn[0])
            precondition(check(out.event(first[0], at: point)!).phase == .began)
            gate.posted(at: 1)
            precondition(!gate.offer(at: 1.001))
            motion.add(dx: 17, dy: 6)
            gate.pause()
            let end = motion.finish()
            precondition(!gate.waiting && end.count == 1 && end[0].phase == .ended)
            precondition(check(out.event(end[0], at: point)!).phase == .ended)
            precondition(camera.end == GestureChannel.turnEnd)
            camera.posted(.turn(end[0]))
            precondition(camera.end == nil && motion.tick(now: 1.002).isEmpty)
            if route.pixelBased {
                let wheel = check(out.wheel(direction, pixels: 10, reverse: false, route: route, at: point)!)
                precondition(wheel.phase.isEmpty && wheel.scrollingDeltaY == CGFloat(10 * direction))
                continue
            }
            if route == .isolated {
                isolated.offer(direction, at: 1, endingTurn: true)
                precondition(isolated.take(at: 1.01) == direction)
                isolated.offer(direction, at: 1.02, endingTurn: false)
                isolated.reset()
                precondition(!isolated.active && isolated.take(at: 1.10) == nil)
            }
            var samples = route.singleStep ? classic.turn(direction, now: 1, reverse: false)
                                           : smooth.turn(direction, now: 1, reverse: false)
            samples.append(route.singleStep ? classic.finish()! : smooth.finish()!)
            precondition(samples.map(\.phase) == [.begin, .change, .end])
            precondition(samples[1].amount * Double(direction) < 0)
            precondition(!smooth.changing && classic.deadline == nil && smooth.deadline == nil)
            for sample in samples {
                let ns = check(sample.event(source: out.source, at: point)!)
                precondition(ns.type == .magnify && ns.phase == sample.phase.appKit)
                if route == .pinch {
                    let packets = camera.pinch(sample)
                    precondition(packets == [.pinch(sample)])
                    camera.posted(packets[0])
                }
            }
            precondition(camera.end == nil)
        }
    }

    static func checkPacing() {
        func expect(_ pass: Bool, line: Int = #line) {
            if !pass { print("调频检查失败，行 \(line)"); exit(1) }
        }
        var groups = 0
        for reduced in [false, true] {
            for free in [false, true] {
                for cue in [MenuCue.play, .uncertain, .friends, .chat, .dialog, .actions, .menu] {
                    var c = PanelCadence()
                    c.reduced = reduced
                    c.free = free
                    let low: Int32 = reduced && !free ? 24 : 60
                    expect(c.rate(at: 0) == low)
                    c.sample(cue, at: 1)
                    expect(c.rate(at: 1.01) == (cue == .play || cue == .uncertain ? low : 60))
                    expect(c.rate(at: 1.46) == low)
                    c.boost(at: 2)
                    c.boost(at: 2.02, for: 0.01)
                    c.boost(at: .nan)
                    expect(c.rate(at: 2.84) == 60)
                    c.boost(at: 2.84)
                    expect(c.rate(at: 3.68) == 60)
                    expect(c.rate(at: 3.70) == low)
                    groups += 1
                }
            }
        }
        print("普通场景、交互、弹窗、菜单及退出后取帧频率通过 \(groups) 组检查")
        // No key or click: vary the delay before the next ordinary scene
        // frame. Model both immediate and one-frame-delayed rate changes.
        for lag in [false, true] {
            var timings: [Double] = []
            for cue in [MenuCue.friends, .dialog, .chat, .actions] {
                for i in 0..<1000 {
                    var f = PanelCadence(), panels = LivePanels()
                    let base = 1.0 / Double(f.rate(at: 0))
                    let first = base * Double(i) / 1000
                    expect(panels.observe(cue, at: first, now: first + 0.004) == .none)
                    f.sample(cue, at: first)
                    let second = first + (lag ? base : 1.0 / Double(f.rate(at: first)))
                    expect(panels.observe(cue, at: second, now: second + 0.004) == .opened(cue, first))
                    timings.append((second + 0.004) * 1000)
                    f.free = true
                    expect(f.rate(at: second + 1) == 60)
                    let close = second + 1
                    expect(panels.observe(.play, at: close, now: close + 0.004) == .none)
                    let finish = close + 1.0/60
                    expect(panels.observe(.play, at: finish, now: finish + 0.004) == .closed(cue, close))
                }
            }
            timings.sort()
            print(String(format: "无按键弹窗 24→60 提速延后 %d 帧，%d 组模拟中位/P95/最大 %.1f/%.1f/%.1f ms",
                         lag ? 1 : 0, timings.count, timings[1999], timings[3799], timings.last!))
        }
        var worst = 0.0, waits = 0.0, inputs = 0
        var sentRange: [Int] = []
        for hz in [125, 240, 250, 500, 1000, 2000, 4000, 8000] {
            for phase in 0..<25 {
                var d = Delivery(), m = Motion()
                var x = 0, y = 0, events = 0
                m.invertX = true
                var timer = Double(phase) / 25 / 240
                var first = true, last = -Double.infinity
                var batch = [Double]()
                func post(_ time: Double) {
                    expect(!batch.isEmpty)
                    if first { expect(time == 0); first = false }
                    for t in batch {
                        worst = max(worst, time - t)
                        waits += time - t
                        inputs += 1
                    }
                    for p in m.tick(now: time, fast: true) where p.phase != .ended {
                        expect(time - last >= 0.00649)
                        last = time
                        x += Int(p.x); y += Int(p.y)
                        events += 1
                        d.posted(at: time)
                    }
                    batch.removeAll(keepingCapacity: true)
                }
                func drain(_ until: Double) {
                    while timer <= until {
                        if d.drain(now: timer, paced: true) { post(timer) }
                        timer += 1.0 / 240
                    }
                }
                for i in 0..<hz {
                    let t = Double(i)/Double(hz)
                    drain(t)
                    let amount = 1500 / Double(hz)
                    m.add(dx: amount, dy: -amount/2)
                    batch.append(t)
                    if d.offer(dx: amount, dy: -amount/2, now: t, paced: true) { post(t) }
                }
                drain(1.05)
                expect(x == 1500 && y == -750 && batch.isEmpty && !d.hasPending)
                expect((100...145).contains(events))
                sentRange.append(events)
            }
        }
        expect(worst < 0.011)
        print(String(format: "流畅优先 %d 组 125–8000 Hz 两轴总量守恒，每秒 %d–%d 批，模拟平均等待 %.2f ms，最久 %.2f ms",
                     sentRange.count, sentRange.min()!, sentRange.max()!, waits * 1000 / Double(inputs), worst * 1000))
        var d = Delivery()
        expect(d.offer(dx: 1, dy: 0, now: 1, paced: true))
        d.posted(at: 1.008)
        expect(!d.offer(dx: 1, dy: 0, now: 1.009, paced: true))
        expect(!d.drain(now: 1.009, paced: true))
        expect(d.offer(dx: -1, dy: 0, now: 1.010, paced: true))
        d.posted(at: 1.010)
        expect(!d.offer(dx: 1, dy: 0, now: 1.012, paced: true))
        expect(d.offer(dx: 1, dy: 0, now: 1.0125, paced: true))
        d.reset()
        expect(d.offer(dx: 1, dy: 0, now: 1.0126, paced: true))
    }

    static func checkEntryProof() {
        let rect = CGRect(x: 100, y: 80, width: 1164, height: 755)
        let game = PlayWindow(pid: 92, number: 81, rect: rect)
        let badWindows = [PlayWindow(pid: 91, number: 81, rect: rect),
                          PlayWindow(pid: 92, number: 82, rect: rect),
                          PlayWindow(pid: 92, number: 81, rect: rect.offsetBy(dx: 1, dy: 1))]
        var proof = EntryProof(game)
        for i in 0..<500 {
            let t = Double(i) * 0.04
            proof.observe(PanelReading(.play), stamp: t, now: t, started: false)
            precondition(!proof.ready(game, now: t, started: true))
        }
        for i in 0..<500 {
            let t = 20 + Double(i) * 0.04
            proof.observe(PanelReading(.uncertain), stamp: t, now: t, started: true)
            precondition(!proof.ready(game, now: t, started: true))
        }
        let blockers: [PanelReading] = [.init(.chat), .init(.dialog), .init(.uncertain),
                                        .init(.friends), .init(.actions), .init(.menu),
                                        .init(.play, returnCue: .menu)]
        for (i, reading) in blockers.enumerated() {
            let t = 40 + Double(i)
            proof.observe(PanelReading(.play), stamp: t, now: t, started: true)
            precondition(!proof.ready(game, now: t, started: true))
            proof.observe(PanelReading(.play), stamp: t + 0.04, now: t + 0.05, started: true)
            precondition(proof.ready(game, now: t + 0.07, started: true))
            precondition(!proof.ready(game, now: t + 0.07, started: false))
            for other in badWindows { precondition(!proof.ready(other, now: t + 0.07, started: true)) }
            precondition(!proof.ready(game, now: t + 0.22, started: true))
            proof.observe(reading, stamp: t + 0.08, now: t + 0.08, started: true)
            proof.observe(PanelReading(.play), stamp: t + 0.07, now: t + 0.09, started: true)
            precondition(!proof.ready(game, now: t + 0.10, started: true))
        }
        print("等待录屏与登录 1000 帧、7 种阻断提示、过期与乱序帧、采集终止和窗口变更通过")
    }

    static func checkEdgePlacement() {
        var checks = 0
        for origin in [CGPoint.zero, CGPoint(x: -1512, y: 120), CGPoint(x: 200, y: -982)] {
            let screen = CGRect(origin: origin, size: CGSize(width: 1512, height: 982))
            let normal = PlayWindow(pid: 26, number: 12, rect: screen.insetBy(dx: 180, dy: 115))
            let full = PlayWindow(pid: 26, number: 12, rect: screen)
            let auto = normal.placing(.automatic, usable: { _ in true })
            for placement in GesturePlacement.allCases {
                for confirmed in [true, false] {
                    for clear in [true, false] {
                        let w = full.placing(placement, usable: { _ in true })
                            .selectingEdge(fullScreen: { confirmed }, unobstructed: { _ in clear })
                        let useRight = confirmed && clear && placement == .automatic
                        precondition(w.usesRightEdge == useRight)
                        if useRight {
                            precondition(!w.inContent(w.anchor) && !PlayWindow.safe(w.anchor, in: screen))
                            precondition(w.anchor.x == screen.maxX - 1 && w.anchor.y == screen.maxY - 104)
                            precondition(PointerCheck.location(w.anchor, in: w, goal: w.anchor) == "全屏右下侧")
                        } else {
                            precondition(w.inContent(w.anchor) && PlayWindow.safe(w.anchor, in: screen))
                            precondition(w.anchor == placement.point(in: screen))
                        }
                        let resting = w.cursorCandidates(on: screen, exclusive: true)[0]
                        for current in [resting, w.anchor] {
                            precondition(w.parkedForResize(current: current, resting: resting, modifier: false) == current)
                            precondition(w.parkedForResize(current: current, resting: resting, modifier: true) == nil)
                            let moved = CGPoint(x: current.x + 12, y: current.y + 15)
                            precondition(w.parkedForResize(current: moved, resting: resting, modifier: false) == nil)
                        }
                        precondition(!w.placing(.automatic, usable: { _ in true }).usesRightEdge)
                        for route in ZoomRoute.allCases {
                            checkReboundInput(old: auto, next: w, route: route)
                            checkReboundInput(old: w, next: auto, route: route)
                            checks += 2
                        }
                    }
                }
            }
        }
        print("只对已确认且无遮挡的全屏窗口启用右侧，双向切换、释放位置、手势与滚轮检查共 \(checks) 组")
    }

    // Verify real zero-motion packets without posting or moving the user's cursor.
    static func checkMenuPointer() {
        var checks = 0
        let output = ScrollOutput()
        for base in [CGPoint.zero, CGPoint(x: -1440, y: -360), CGPoint(x: 1512, y: 200)] {
            let screen = CGRect(origin: base, size: CGSize(width: 1440, height: 900))
            for rect in [screen, screen.insetBy(dx: 60, dy: 65), screen.insetBy(dx: 460, dy: 280)] {
                for mode in GesturePlacement.allCases {
                    let w = PlayWindow(pid: 26, number: 12, rect: rect)
                        .placing(mode, usable: { _ in true })
                        .selectingEdge(fullScreen: { rect == screen }, unobstructed: { _ in true })
                    let safe: (CGPoint) -> Bool = { PlayWindow.safe($0, in: screen) && w.inContent($0) }
                    let desired = CGPoint(x: rect.midX - 35, y: rect.midY + 30)
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let edge = CGPoint(x: rect.maxX - 1, y: rect.midY)
                    precondition(w.menuPoint(origin: desired, usable: safe) == desired)
                    precondition(w.menuPoint(origin: edge, usable: safe) == center)
                    precondition(w.menuPoint(origin: nil, usable: safe) == center)
                    precondition(w.menuPoint(origin: desired, usable: { _ in false }) == nil)
                    let alternative = w.menuPoint(origin: nil, usable: { $0 != center && safe($0) })!
                    precondition(alternative.x < center.x && safe(alternative))
                    precondition(w.endPoint(nil, owned: { _ in true }) == w.anchor)
                    precondition(w.endPoint(edge, owned: { _ in true }) == w.anchor)
                    precondition(w.endPoint(desired, owned: { _ in false }) == w.anchor)
                    for target in [desired, center, alternative] {
                        let destination = w.endPoint(target, owned: safe)
                        precondition(destination == target)
                        let turn = output.event(Pulse(x: 0, y: 0, phase: .ended), at: w.anchor)!
                        let pinch = Zoom.Sample(phase: .end, amount: 0).event(source: nil, at: w.anchor)!
                        turn.location = destination
                        pinch.location = destination
                        precondition(turn.location == target && pinch.location == target)
                        let scroll = NSEvent(cgEvent: turn)!
                        let zoom = NSEvent(cgEvent: pinch)!
                        precondition(scroll.phase == .ended && scroll.scrollingDeltaX == 0 && scroll.scrollingDeltaY == 0)
                        precondition(zoom.phase == .ended && zoom.magnification == 0)
                        checks += 1
                    }
                }
            }
        }
        print("菜单指针返回、遮挡回退、转向和缩放零位移结束事件通过 \(checks) 组")
    }

    static func checkParking() {
        var n = 0
        for origin in [CGPoint.zero, CGPoint(x: -1440, y: -360), CGPoint(x: 1512, y: 200)] {
            let screen = CGRect(origin: origin, size: CGSize(width: 1440, height: 900))
            for rect in [screen, screen.insetBy(dx: 60, dy: 65), screen.insetBy(dx: 460, dy: 280),
                         screen.insetBy(dx: 0, dy: 32)] {
                let w = PlayWindow(pid: 1, number: 2, rect: rect)
                for exclusive in [true, false] {
                    let choices = w.cursorCandidates(on: screen, exclusive: exclusive)
                    precondition(!choices.isEmpty && choices.allSatisfy { p in
                        PlayWindow.safe(p, in: screen) && p.x <= rect.midX && p != w.anchor &&
                        rect.contains(p) && (exclusive || w.inContent(p))
                    })
                    if exclusive && rect.minY >= screen.minY + 56 { precondition(!w.inContent(choices[0])) }
                    if rect == screen { precondition(choices[0].x == screen.midX && choices[0].y >= screen.maxY - 20) }
                    precondition(w.inContent(w.anchor) && w.anchor.x == rect.minX + 12)
                    precondition(w.anchor.y == rect.midY)
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let edge = CGPoint(x: rect.maxX - 15, y: rect.minY + 60)
                    let goal = choices[0]
                    precondition(["标题栏", "下边缘"].contains(PointerCheck.location(goal, in: w, goal: goal)))
                    precondition(PointerCheck.location(center, in: w, goal: goal) == "游戏中央")
                    precondition(PointerCheck.location(edge, in: w, goal: goal) == "其他位置")
                    precondition(PointerCheck.location(w.anchor, in: w, goal: goal) == "手势位置（左边缘）")
                    for p in choices { precondition(p.y < rect.minY + 25 || (p.x == rect.midX && p.y >= rect.maxY - 42)) }
                    n += 1
                }
            }
        }
        print("光标和滚动事件分离、标题栏、全屏下边缘、负坐标、通知区域防误触通过 \(n) 组")
    }

    static func main() {
        checkEntryProof()
        checkMenuPointer()
        checkParking()
        checkEdgePlacement()
        let updated = PlayWindow(pid: 452, number: 790, rect: CGRect(x: -1512, y: 30, width: 1184, height: 744))
        for bits in 0..<64 {
            let ok = GameFrame.Stamp.accepts(updated, id: bits & 1 == 0 ? 790 : 789,
                pid: bits & 2 == 0 ? 452 : 451, bundle: bits & 4 == 0 ? PlayWindow.id : "other.app",
                onScreen: bits & 8 == 0, layer: bits & 16 == 0 ? 0 : 1,
                size: CGSize(width: bits & 32 == 0 ? 1184 : 900, height: 744))
            precondition(ok == (bits == 0))
        }
        for count in 0...3 {
            for role in [kAXWindowRole, kAXGroupRole] {
                for subrole in [kAXStandardWindowSubrole, kAXDialogSubrole] {
                    let expected = count == 1 && role == kAXWindowRole && subrole == kAXStandardWindowSubrole
                    precondition(EditorProbe.isSingleScene(count: count, role: role, subrole: subrole) == expected)
                }
            }
        }
        print("游戏更新后窗口归属与尺寸检查 64 组、主窗口改名与弹窗排除 16 组通过")
        checkWindowTransitions()
        checkWheelPackets()
        checkPacing()
        typealias Entry = [String: Any]
        let pid: pid_t = 2026
        let main = CGRect(x: 12, y: 40, width: 1164, height: 755)
        let target = PlayWindow(pid: pid, number: 101, rect: main)
        let stamp = GameFrame.Stamp(window: target, created: 1)
        for owner in [pid, pid + 1] {
            for number in [101, 102] {
                for bounds in [main, main.offsetBy(dx: 1, dy: 1), main.insetBy(dx: 10, dy: 10)] {
                    for now in [0.99, 1, 1.1, 2.9999, 3, 4, .nan, .infinity] {
                        let candidate = PlayWindow(pid: owner, number: number, rect: bounds)
                        let identical = owner == pid && number == 101 && bounds == main
                        precondition(target.sameWindow(as: candidate) == (owner == pid && number == 101))
                        precondition(stamp.usable(for: candidate, now: now) == (identical && now >= 1 && now < 3))
                    }
                }
            }
        }
        print("前台窗口过滤器的归属、编号、位置、大小和时效通过 96 项检查")
        var checks = 0
        for cue in [MenuCue.play,.menu,.dialog,.actions,.uncertain,.chat,.friends] {
            for delta in [-0.001,0,0.002,0.017,0.034,0.0499,0.0501,0.12,Double.nan,Double.infinity] {
                let reading = PanelReading(cue)
                let e = GameFrame.Evidence(reading:reading, stamp:1)
                for earliest in [0.0,0.92,1,1.001,Double.nan] {
                    let expected = delta >= 0 && delta <= 0.05 && 1 >= earliest
                    precondition(e.matches(after:earliest, now:1 + delta) == expected)
                    precondition(e.reading.cue == cue && e.reading.returnCue == cue)
                    checks += 1
                }
            }
        }
        print("交互前旧帧、超时帧和非有限时间检查通过 \(checks) 项")
        for hz in [125,250,500,1000,2000,4000,8000] {
            var rate = MotionCadence()
            precondition(rate.nanos == 8_333_333)
            precondition(rate.change(at:0,moving:true))
            for i in 1...hz {
                let t = Double(i)/Double(hz)
                precondition(!rate.change(at:t,moving:true))
                precondition(!rate.change(at:t,moving:false))
                precondition(rate.nanos == 4_166_667)
            }
            precondition(!rate.change(at:1.119,moving:false))
            precondition(rate.change(at:1.121,moving:false))
            precondition(!rate.change(at:2,moving:false))
            precondition(rate.nanos == 8_333_333 && rate.change(at:2,moving:true))
        }
        print("125–8000 Hz 连续输入与停手降频检查通过 7 组")
        let layerKey = kCGWindowLayer as String
        let ownerKey = kCGWindowOwnerPID as String
        let numberKey = kCGWindowNumber as String
        let boundsKey = kCGWindowBounds as String

        func entry(_ number: Int, _ rect: CGRect, owner: pid_t = 2026, layer: Int = 0) -> Entry {
            [ownerKey: NSNumber(value: owner),
             numberKey: NSNumber(value: number),
             layerKey: NSNumber(value: layer),
             boundsKey: rect.dictionaryRepresentation]
        }
        var count = 0
        func expect(_ list: [Entry], number: Int? = nil, rect: CGRect? = nil, line: UInt = #line) {
            count += 1
            let result = PlayWindow.select(pid: pid, windows: list)
            guard let number, let rect else {
                precondition(result == nil, "WindowTests.swift:\(line) 意外选中窗口")
                return
            }
            guard let window = result else {
                preconditionFailure("WindowTests.swift:\(line) 未选中窗口 \(number)")
            }
            precondition(window.pid == pid && window.number == number && window.rect == rect,
                         "WindowTests.swift:\(line) 选中窗口或坐标错误")
            precondition(window.inContent(window.anchor) && window.anchor.x == rect.minX + 12,
                         "WindowTests.swift:\(line) 默认转向事件未落在目标窗口左边缘")
        }

        let game = entry(101, main)
        let overlay = entry(100, CGRect(x: 20, y: 10, width: 66, height: 20))
        let other = entry(102, main, owner: pid + 1)
        let floating = entry(103, main, layer: 3)
        let background = entry(104, main, layer: -1)
        var hidden = game, transparent = game, visible = entry(113, main)
        hidden[kCGWindowIsOnscreen as String] = false
        transparent[kCGWindowAlpha as String] = CGFloat.zero
        visible[kCGWindowIsOnscreen as String] = true
        visible[kCGWindowAlpha as String] = 1.0
        expect([hidden, transparent])
        expect([hidden, transparent, visible], number: 113, rect: main)
        expect([])
        expect([overlay])
        expect([overlay, game], number: 101, rect: main)
        expect([other, floating, background])
        expect([other, floating, background, overlay, game], number: 101, rect: main)
        expect([game, entry(105, CGRect(x: 0, y: 0, width: 1920, height: 1080))],
               number: 101, rect: main)

        for key in [ownerKey, layerKey, numberKey, boundsKey] {
            var incomplete = entry(106, main)
            incomplete.removeValue(forKey: key)
            expect([incomplete])
            expect([incomplete, game], number: 101, rect: main)
        }
        var broken = entry(107, main)
        broken[boundsKey] = ["X": 0, "Y": 0, "Width": 960]
        expect([[:], broken, game], number: 101, rect: main)
        broken[boundsKey] = "invalid bounds"
        expect([broken])

        let left = CGRect(x: -1920, y: 32, width: 1200, height: 800)
        let above = CGRect(x: -180, y: -1080, width: 1600, height: 900)
        expect([overlay, entry(108, left), game], number: 108, rect: left)
        expect([other, entry(109, above)], number: 109, rect: above)

        let minimum = CGRect(x: 0, y: 0, width: 380, height: 240)
        let narrow = entry(110, CGRect(x: 0, y: 0, width: 379, height: 800))
        let short = entry(111, CGRect(x: 0, y: 0, width: 1164, height: 239))
        expect([narrow, short])
        expect([narrow, short, entry(112, minimum), game], number: 112, rect: minimum)
        print("窗口选择通过 \(count) 项检查")
        for transport in ["USB", "Bluetooth", "Bluetooth Low Energy"] {
            precondition(ExternalMousePolicy.eligible(transport: transport, internalDevice: false, mouse: true, other: false))
            precondition(!ExternalMousePolicy.eligible(transport: transport, internalDevice: true, mouse: true, other: false))
            precondition(!ExternalMousePolicy.eligible(transport: transport, internalDevice: false, mouse: true, other: true))
            precondition(!ExternalMousePolicy.eligible(transport: transport, internalDevice: false, mouse: false, other: false))
        }
        precondition(!ExternalMousePolicy.eligible(transport: "FIFO", internalDevice: false, mouse: true, other: false))
        precondition(ExternalMousePolicy.recent(buttonUp: 1, now: 1.015))
        precondition(!ExternalMousePolicy.recent(buttonUp: 1, now: 1.2))
        precondition(!ExternalMousePolicy.recent(buttonUp: 1, now: 0.95))
        print("外接鼠标匹配及过期右键过滤通过 16 项检查")
        var auto = AutoEntry()
        let old = auto.schedule()!
        precondition(auto.schedule() == nil)
        auto.reset()
        let current = auto.schedule()!
        precondition(!auto.ready(old) && auto.ready(current))
        let retry = auto.schedule()!
        precondition(auto.ready(retry))
        auto.started()
        precondition(auto.schedule() == nil)
        auto.reset()
        precondition(auto.schedule() != nil)
        auto.visit(91)
        let stale = auto.schedule()!
        auto.visit(92)
        let relaunched = auto.schedule()!
        precondition(!auto.ready(stale) && auto.ready(relaunched))
        auto.started()
        auto.visit(92)
        precondition(auto.schedule() == nil)
        auto.visit(93)
        precondition(auto.schedule() != nil)
        for key in [Int64(54),55,58,61] {
            precondition(CursorKey.command.matches(key) == (key < 58))
            precondition(CursorKey.option.matches(key) == (key >= 58))
        }
        precondition(!CursorKey.command.matches(53) && !CursorKey.option.matches(53))
        print("自动进入、长按释放后不重入及左右 Option/Command 检查通过")
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let view = PlayWindow(pid: pid, number: 1, rect: screen)
        precondition(PlayWindow.safe(view.anchor, in: screen))
        precondition(view.anchor == CGPoint(x: 12, y: 491))
        let original = view.placing(.original, usable: { _ in true })
        precondition(abs(original.anchor.x / screen.width - 0.58) < 0.0001)
        precondition(abs(original.anchor.y / screen.height - 0.52) < 0.0001)
        let clipped = view.placing(.left, usable: { $0.x > 15 })
        precondition(clipped.placement == .lower && clipped.anchor.y == screen.maxY - 16)
        precondition(clipped.anchor.x == screen.midX && PlayWindow.safe(clipped.anchor, in: screen))
        let top = PlayWindow(pid: pid, number: 1, rect: screen.insetBy(dx: 40, dy: 38))
        let title = top.cursorCandidates(on: screen, exclusive: true).first!
        precondition(!top.inContent(title) && title.y < top.rect.minY + 25 && PlayWindow.safe(title, in: screen))
        for r in [view, clipped, original] {
            for i in 0..<600 {
                let pulse = Pulse(x: i % 2 == 0 ? 10 : -10, y: -7, phase: .changed)
                let turn = ScrollOutput().event(pulse, at: r.anchor)!
                precondition(turn.location == r.anchor)
                let wheel = Zoom.Sample(phase: .change, amount: 0.03).event(source: nil, at: r.anchor)!
                precondition(wheel.location == turn.location)
            }
        }
        print("3 种位置下共 1,800 对转向与缩放事件的坐标一致，左侧越界时改用下边缘")
        precondition(!PlayWindow.safe(CGPoint(x: 1502, y: 500), in: screen))
        precondition(!PlayWindow.safe(CGPoint(x: 1300, y: 30), in: screen))
        precondition(!PlayWindow.safe(CGPoint(x: -100, y: 350), in: left))
        precondition(PlayWindow.safe(CGPoint(x: -1200, y: 350), in: left))
        print("光标停放位置及通知区域避让检查通过")
        for frame in [main, left, above, screen] {
            let game = PlayWindow(pid: pid, number: 1, rect: frame)
            for x in [frame.minX - 150, frame.midX, frame.maxX + 150] {
                for y in [frame.minY - 100, frame.midY, frame.maxY + 100] {
                    let p = CGPoint(x: x, y: y)
                    precondition(game.inContent(p) == (x == frame.midX && y == frame.midY))
                }
            }
            precondition(!game.inContent(CGPoint(x: frame.midX, y: frame.minY + 18)))
            precondition(!game.inContent(CGPoint(x: frame.maxX - 2, y: frame.midY)))
            precondition(game.inContent(game.anchor))
        }
        precondition(CursorKey.option.outsideClick([.maskAlternate, .maskAlphaShift]) == [.maskAlphaShift])
        for modifier in [CGEventFlags.maskShift, .maskControl, .maskCommand] {
            let flags: CGEventFlags = [.maskAlternate, modifier]
            precondition(CursorKey.option.outsideClick(flags) == flags)
            precondition(CursorKey.command.outsideClick(flags) == flags)
        }
        precondition(CursorKey.command.outsideClick(.maskCommand) == .maskCommand)
        print("窗口内外及多屏恢复区域通过 48 项检查，窗口外单独 Option 点击与系统组合键检查通过")
        for bits in 0..<256 {
            let result = CameraReturn.decision(frontmost: bits & 1 == 0, inside: bits & 2 == 0,
                modifier: bits & 4 != 0, escape: bits & 8 != 0, clicking: bits & 16 != 0,
                menu: bits & 32 != 0, editing: bits & 64 != 0, inspecting: bits & 128 != 0)
            precondition(result == (bits == 0 ? .resume : (bits % 2 == 1 ? .release : .wait)))
        }
        print("前台、窗外、临时光标、Esc、拖动、菜单、输入及识别中的 256 组重锁条件通过")
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXStaticTextRole, kAXGroupRole, "AXText",
                     kAXButtonRole, kAXWindowRole, kAXScrollAreaRole, kAXImageRole] {
            let editable = role == kAXTextFieldRole || role == kAXTextAreaRole
            let cancellable = [kAXStaticTextRole, kAXGroupRole, "AXText"].contains(role)
            for depth in 0...3 {
                for actions in [[], [kAXPressAction], [kAXCancelAction], [kAXPressAction, kAXCancelAction]] {
                    let kind = EditorProbe.kind(role: role, depth: depth, actions: actions)
                    precondition((kind == .editable) == editable)
                    precondition((kind == .panel) == (depth > 0 && cancellable && actions.contains(kAXCancelAction)))
                }
            }
        }
        for delay in stride(from: 0, through: 3000, by: 5) {
            var schedule = EditorSchedule()
            var detected: Int?
            for ms in stride(from: 0, through: 3400, by: 8) {
                let t = Double(ms) / 1000
                if ms == 0 || ms == 112 { schedule.interaction(at: t) }
                if schedule.due(at: t) && ms >= delay { detected = ms; break }
            }
            precondition(detected != nil && detected! - delay <= (delay < 940 ? 32 : 336))
        }
        print("144 组控件、层级和取消操作检查，601 组输入框出现时机检查通过")
        for reverse in [false, true] {
            var zoom = Zoom()
            precondition(zoom.turn(0, now: 1, reverse: reverse).isEmpty)
            let up = zoom.turn(1, now: 1, reverse: reverse)
            let down = zoom.turn(-1, now: 1.02, reverse: reverse)
            precondition(up.count == 2 && up[0].phase == .begin && up[1].phase == .change)
            precondition(down.count == 1 && down[0].phase == .change)
            precondition(up[1].amount == -down[0].amount && (up[1].amount > 0) == reverse)
            let fast = zoom.turn(Int.min, now: 1.03, reverse: reverse)
            precondition(abs(fast[0].amount) < 0.2 && zoom.deadline! > 1.13)
            let end = zoom.finish()!
            precondition(end.phase == .end && end.amount == 0 && zoom.finish() == nil && zoom.deadline == nil)
            for sample in up + down + fast + [end] {
                guard let e = sample.event(source: nil, at: view.anchor),
                      let n = NSEvent(cgEvent: e) else { preconditionFailure("无法构造缩放手势") }
                precondition(n.type == .magnify && n.phase == sample.phase.appKit)
                precondition(abs(n.magnification - sample.amount) < 0.00001)
            }
        }
        print("滚轮缩放通过 10 项 AppKit 手势解析及正反向、限幅、收尾检查")
    }
}
