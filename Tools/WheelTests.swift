import AppKit

// Model only the mapper, never a system-wide event tap or an actual mouse.
// Count queued callbacks assuming every report has its own run-loop turn.
@main
enum WheelTests {
    static func check(_ value: Bool, line: Int = #line) {
        if !value { print("滚轮与位移检查失败，行 \(line)"); exit(1) }
    }

    static func classics() {
        for old: String? in [nil, "普通滚轮", "兼容滚轮", "双指捏合", ""] {
            check(ZoomRoute.saved(old) == .classic)
        }
        for mode in ZoomRoute.allCases { check(ZoomRoute.saved(mode.rawValue) == mode) }
        let origin = CGPoint(x: 511.5, y: 436.75)
        let source = CGEventSource(stateID: .privateState)
        var checks = 0
        func verify(_ s: Zoom.Sample, _ phase: Zoom.Phase, _ amount: Double) {
            guard let e = s.event(source: source, at: origin), let n = NSEvent(cgEvent: e)
            else { check(false); return }
            check(s.phase == phase && s.amount == amount)
            check(n.type == .magnify && n.phase == phase.appKit)
            check(abs(n.magnification - amount) < 0.00001)
            check(e.location == origin && e.flags.isEmpty)
            checks += 1
        }
        for reverse in [false, true] {
            for hz in [8, 10, 30, 60, 120, 500, 1000, 8000] {
                var z = ClassicZoom(), camera = GestureChannel()
                let start = Pulse(x: 13, y: -9, phase: .began)
                for p in camera.turn(start, independent: false) { camera.posted(p) }
                check(z.finish() == nil)
                for bad in [Double.nan, .infinity, -.infinity] {
                    check(z.turn(1, now: bad, reverse: reverse).isEmpty && z.deadline == nil)
                }
                for i in 0..<160 {
                    let t = Double(i) / Double(hz)
                    if let d = z.deadline, t >= d || i % 37 == 0 {
                        verify(z.finish()!, .end, 0)
                        check(z.finish() == nil && z.deadline == nil)
                    }
                    let ticks = [1, -1, -2, 3, 2, Int.max, Int.min, -3][i % 8]
                    let first = z.deadline == nil
                    let events = z.turn(ticks, now: t, reverse: reverse)
                    check(events.count == (first ? 2 : 1))
                    if first { verify(events[0], .begin, 0) }
                    verify(events.last!, .change, Double(max(-3,min(3,ticks))) * (reverse ? 0.065 : -0.065))
                    check(z.turn(0, now: t + 1, reverse: reverse).isEmpty)
                    check(z.deadline == t + 0.105)
                    check(camera.active == .turn)
                    let next = camera.turn(start, independent: false)
                    check(next == [.turn(Pulse(x: 13, y: -9, phase: .changed))])
                    for p in next { camera.posted(p) }
                }
                verify(z.finish()!, .end, 0)
                check(z.finish() == nil && camera.end == GestureChannel.turnEnd)
            }
        }
        // An overdue timer by itself did not split 5.6's gesture.
        var late = ClassicZoom()
        check(late.turn(1, now: 0, reverse: false).count == 2)
        check(late.turn(-1, now: 0.109, reverse: false) == [Zoom.Sample(phase: .change, amount: 0.065)])
        verify(late.finish()!, .end, 0)
        for sign in [-1, 1] {
            var p = ZoomPreview(direction: sign, start: 0)!
            check(p.take(at: -.infinity) == nil)
            var requests: [Int] = []
            for millis in 0..<1000 {
                if let d = p.take(at: Double(millis)/1000) { requests.append(d) }
            }
            check(requests == Array(repeating: sign, count: 5))
        }
        check(ZoomPreview(direction: 0, start: 0) == nil)
        print("经典 5.6 捏合 \(checks) 个事件，方向、反向、手势收尾、相机连续性及试滚次数检查通过")
    }

    static func trialWheel() {
        var comparisons = 0
        for sign in [-1,1] {
            for reverse in [false,true] {
                for hz in [60,75,90,120,144,240] {
                    for phase in 0..<20 {
                        var preview = ZoomPreview(direction: sign, start: 0)!
                        var p = ClassicZoom(), live = ClassicZoom(), focus = PreviewWheel()
                        var expected: [Zoom.Sample] = [], seen: [Zoom.Sample] = []
                        for i in 0..<hz {
                            let time = (Double(i)+Double(phase)/20) / Double(hz)
                            if let d = preview.take(at:time) {
                                expected += p.turn(d,now:time,reverse:reverse)
                                focus.offer(d,at:time,endingTurn:false)
                            }
                            if let d = focus.take(at:time) {
                                seen += live.turn(d,now:time,reverse:reverse)
                            }
                            check(p.deadline == live.deadline && expected == seen)
                            if let last = p.deadline, time >= last {
                                expected.append(p.finish()!); seen.append(live.finish()!)
                                focus.reset()
                            }
                        }
                        check(expected.count == 7 && seen == expected && !focus.active)
                        comparisons += 1
                    }
                }
            }
        }
        var cases = 0
        for rate in [10,15,30,60,90,120,240,500,1000,4000,8000] {
            for position in 0..<20 {
                for ending in [false,true] {
                    var f = PreviewWheel()
                    var latest = 0.0, sign = 0, next = Double(position)/2400, changes = 0
                    func step(_ t: Double) {
                        if let d = f.take(at:t) {
                            check(d.signum() == sign && abs(d) <= 3 && t - latest <= 0.060)
                            if ending && changes == 0 { check(t >= 0.007) }
                            changes += 1
                        }
                    }
                    for i in 0..<rate {
                        let at = Double(i) / Double(rate)
                        while next < at { step(next);next += 1.0/120 }
                        latest = at
                        sign = (i % 5 < 3) ? -1 : 1
                        f.offer(sign,at:at,endingTurn:ending)
                        check(f.pending.signum() == sign && !f.intentional(1,-1,at:at))
                        var menu = f
                        menu.reset()
                        check(!menu.active && menu.pending == 0 && menu.take(at:at+0.050) == nil)
                    }
                    while next < 1.20 { step(next);next += 1.0/120 }
                    check(f.pending == 0 && changes > 0 && changes <= min(rate, 123))
                    cases += 1
                }
            }
        }
        var f = PreviewWheel()
        f.offer(1,at:1,endingTurn:true)
        check(f.take(at:1.006) == nil && f.take(at:1.008) == 1)
        check(!f.intentional(1,1,at:1.020) && !f.intentional(1,0,at:1.047))
        check(f.intentional(14,1,at:1.048))
        f.reset()
        f.offer(Int.max,at:2,endingTurn:false)
        f.offer(Int.min,at:2.001,endingTurn:false)
        check(f.take(at:2.002) == -3)
        f.offer(1,at:2.003,endingTurn:false)
        check(f.take(at:2.004) == 1)
        f.offer(1,at:2.005,endingTurn:false)
        check(f.take(at:2.006) == nil && f.take(at:2.200) == nil)
        check(f.expired == 1 && f.pending == 0)
        f.reset()
        f.offer(0,at:2,endingTurn:false)
        f.offer(1,at:.nan,endingTurn:false)
        check(!f.active)
        f.offer(1,at:3,endingTurn:true)
        check(f.take(at:3.5) == nil && !f.active)
        print("试滚按钮与实体同节奏 \(comparisons) 组逐步一致，\(cases) 组连续、反向、抖动与中断检查通过")
    }

    static func pixels() {
        var n = 0
        for reverse in [false,true] {
            for value in [Int.min,-30,-1,0,1,3,5,10,36,40,120,Int.max] {
                var channel = GestureChannel()
                let start = Pulse(x: 9, y: -4, phase: .began)
                for p in channel.turn(start,independent:false) { channel.posted(p) }
                for tick in [Int.max, -1, 1, -2, 2, 3, -3, 1, -1,Int.min] {
                    let p = PixelWheel.pulse(tick, pixels:value, reverse:reverse)!
                    check(p.x == 0 && p.phase == .changed)
                    check(Int(p.y) == max(-3,min(3,tick)) * min(40,max(1,value)) * (reverse ? -1 : 1))
                    check(PixelWheel.pulse(0,pixels:value,reverse:reverse) == nil)
                    check(channel.active == .turn)
                    check(channel.turn(start,independent:false) == [.turn(Pulse(x:9,y:-4,phase:.changed))])
                    n += 1
                }
            }
        }
        print("像素缩放 \(n) 组，方向、单格幅度、极值、换向和连续转向通过")
    }

    static func batch() {
        var cases = 0
        for hz in [125, 250, 500, 1000, 2000, 4000, 8000] {
            var first = 0
            for display in [60, 80, 90, 120] {
                for offset in 0..<20 {
                    var batch = PointerBatch(), gate = RefreshGate()
                    var requested = 0, resultX = 0.0, resultY = 0.0
                    var inputX = 0.0, inputY = 0.0
                    var next = Double(offset) / 20 / Double(display)
                    func apply(_ d: (Double,Double)?) {
                        if let (x,y) = d { resultX += x; resultY += y }
                    }
                    func drain(_ t: Double) {
                        if gate.frame(at: t) {
                            apply(batch.take(fromCallback: false))
                            gate.posted(at: t)
                        }
                    }
                    for i in 0..<hz {
                        let now = Double(i)/Double(hz), x = i % 11 == 0 ? -1.0 : 2.0, y = i % 7 == 0 ? 3.0 : -1.0
                        while next <= now { drain(next); next += 1.0 / Double(display) }
                        inputX += x; inputY += y
                        let enqueue = batch.append(x: x, y: 0, waitingForDisplay: gate.waiting)
                        check(!batch.append(x: 0, y: y, waitingForDisplay: gate.waiting))
                        if enqueue {
                            requested += 1
                            apply(batch.take(fromCallback: true))
                            if gate.offer(at: now) { gate.posted(at: now) }
                        }
                    }
                    while next < 1.2 { drain(next); next += 1.0 / Double(display) }
                    check(!batch.scheduled && !gate.waiting)
                    check(resultX == inputX && resultY == inputY && requested <= display + 2)
                    if display == 120, offset == 0 { first = requested }
                    cases += 1
                }
            }
            print("模拟 \(hz) Hz 位移跟随 120 Hz 刷新，主队列任务 \(hz) → \(first)")
        }
        var b = PointerBatch()
        check(!b.append(x: .nan, y: 1, waitingForDisplay: false))
        check(b.append(x: 1, y: 1, waitingForDisplay: false))
        check(b.take(fromCallback: false)?.0 == 1 && b.scheduled)
        check(!b.append(x: 2, y: 0, waitingForDisplay: false))
        check(b.take(fromCallback: true)?.0 == 2 && !b.scheduled)
        check(!b.append(x: 2, y: 0, waitingForDisplay: true))
        b = PointerBatch()
        check(b.take(fromCallback: false) == nil)
        print("\(cases) 组位移合并无丢失，已释放设备的尾批不会跨入新会话")
    }

    static func handoff() {
        for dx in -5...5 {
            for dy in -5...5 {
                var grace = PinchGrace()
                grace.began(at: 1)
                let first = grace.offer(Double(dx), Double(dy), at: 1.003)
                check((first != nil) == (abs(dx) + abs(dy) > 3))
                grace.began(at: 1.011)
                check(grace.due(at: 1.013) == nil)
                let result = first ?? grace.due(at: 1.017)
                check((result?.0 ?? 0) == Double(dx) && (result?.1 ?? 0) == Double(dy))
                check(!grace.waiting && grace.due(at: 1.060) == nil)
            }
        }
        var grace = PinchGrace()
        grace.began(at: 1)
        check(grace.offer(-1, 1, at: 1.002) == nil)
        check(grace.offer(1, -1, at: 1.005) == nil)
        check(!grace.waiting && grace.due(at: 1.060) == nil)
        grace.began(at: 2)
        check(grace.offer(-2, 1, at: 2.001) == nil)
        let strong = grace.offer(-5, 2, at: 2.003)
        check(strong?.0 == -7 && strong?.1 == 3 && !grace.waiting)
        var hit = GestureTarget(), queries = 0
        func allowed(_ t: Double, _ completed: Double, _ first: Bool = false) -> Bool {
            hit.allows(session: 1, now: t, locked: true, beginning: first,
                       front: { true }, hit: { queries += 1; return true }, finishedAt: { completed })
        }
        check(allowed(1, 1.004, true))
        check(allowed(1.018, 1.018) && queries == 1)
        check(allowed(1.021, 1.021) && queries == 2)
        check(allowed(1.022, 1.067, true) && queries == 3)
        check(allowed(1.068, 1.070) && queries == 4)
        check(!allowed(2, 1.99) && !allowed(2, .nan))
        print("捏合微移、反向、主动转向及窗口命中时效检查通过")
    }

    static func main() {
        classics()
        trialWheel()
        pixels()
        batch()
        handoff()
    }
}
