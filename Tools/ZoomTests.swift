import AppKit

@main
enum ZoomTests {
    static func check(_ ok: Bool, _ line: Int = #line) {
        guard ok else { print("缩放或投递检查失败，行 \(line)"); exit(1) }
    }

    static func main() {
        var count = 0, native = 0, longest = 0.0
        let anchor = CGPoint(x: 498, y: 374)
        for hz in [120, 240] {
            for offset in 0..<20 {
                for reverse in [false, true] {
                    for ticks in [Int.min, -3, -2, -1, 1, 2, 3, Int.max] {
                        var z = Zoom()
                        var events = z.turn(ticks, now: 1, reverse: reverse)
                        check(events.map(\.phase) == [.begin, .change])
                        check(z.advance(at: 1) == nil)
                        var ends = 1.0
                        for i in 1...22 {
                            let now = 1 + (Double(i) - Double(offset)/20)/Double(hz)
                            if let e = z.advance(at: now) {
                                check(now - ends >= Zoom.minimumGap)
                                events.append(e)
                                ends = now
                            }
                        }
                        longest = max(longest, ends - 1)
                        check(!z.changing && ends - 1 < 0.052)
                        check(events.count == 7 && events.dropFirst().allSatisfy { $0.phase == .change })
                        let expected = Double(min(3, max(-3, ticks))) * (reverse ? 0.065 : -0.065)
                        check(abs(events.map(\.amount).reduce(0,+) - expected) < 1e-12)
                        check(events.dropFirst().allSatisfy { $0.amount * expected > 0 && abs($0.amount/expected) <= 0.20001 })
                        check(abs(events[1].amount/expected - 0.18) < 1e-9)
                        events.append(z.finish()!)
                        check(events.last?.phase == .end && z.finish() == nil && z.deadline == nil)
                        if offset == 0 {
                            for e in events {
                                guard let event = e.event(source: nil, at: anchor), let n = NSEvent(cgEvent: event)
                                else { check(false); return }
                                check(event.location == anchor && n.type == .magnify && n.phase == e.phase.appKit)
                                check(abs(n.magnification - e.amount) < 0.00001)
                                native += 1
                            }
                        }
                        let raw = z.turn(ticks, now: 2, reverse: reverse, smooth: false)
                        check(raw.count == 2 && raw.last?.amount == expected && !z.changing)
                        check(z.deadline == 2.105 && z.advance(at: 2.05) == nil)
                        count += 1
                    }
                }
            }
        }
        print(String(format: "滚轮 %d 组单格、连格、反向及直接模式，%d 个 AppKit 事件，模拟最晚完成 %.2f ms", count, native, longest * 1000))
        burst()
        cancellation()
        target()
    }

    static func burst() {
        var groups = 0
        for hz in [120, 240] {
            for period in [20, 25, 30, 40, 50, 80, 100] {
                for offset in 0..<10 {
                    var z = Zoom(), sum = 0.0, changes = 0
                    var timer = Double(offset) / 10 / Double(hz)
                    for i in 0..<20 {
                        let now = Double(i * period) / 1000
                        while timer < now {
                            if let e = z.advance(at: timer) { sum += e.amount; changes += 1 }
                            timer += 1 / Double(hz)
                        }
                        for e in z.turn(1, now: now, reverse: false) where e.phase == .change {
                            sum += e.amount
                            changes += 1
                        }
                    }
                    for _ in 0..<22 {
                        if let e = z.advance(at: timer) { sum += e.amount; changes += 1 }
                        timer += 1 / Double(hz)
                    }
                    check(abs(sum + 20 * Zoom.notch) < 1e-9 && changes > 20 && !z.changing)
                    groups += 1
                }
            }
        }
        for hz in [125, 250, 500, 1000, 2000, 4000, 8000] {
            for alternating in [true, false] {
                var z = Zoom(), previous = -Double.infinity, n = 0
                for i in 0..<hz {
                    let now = Double(i)/Double(hz), step = alternating && i % 2 == 1 ? -1 : 1
                    for e in z.turn(step, now: now, reverse: false) where e.phase == .change {
                        check(e.amount * Double(step) < 0 && abs(e.amount) <= Zoom.burstLimit * 0.181)
                        check(now - previous >= Zoom.minimumGap)
                        previous = now
                        n += 1
                    }
                    check(z.advance(at: now) == nil)
                }
                check(n <= 167)
                // Even sustained input occupies only the six pending slots.
                for i in 1...6 { _ = z.advance(at: 1 + Double(i)/120) }
                check(!z.changing)
            }
        }
        print("滚轮 \(groups) 组普通连滚总量守恒，14 组 125–8000 Hz 连滚及换向限速通过")
    }

    static func cancellation() {
        for interval in 0...150 {
            let now = 1 + Double(interval)/1000
            var z = Zoom()
            _ = z.turn(1, now: 1, reverse: false)
            let changes = z.turn(-1, now: now, reverse: false)
            check(changes.allSatisfy { $0.amount >= 0 })
            if interval >= 141 { check(changes.map(\.phase) == [.end, .begin, .change]) }
            for i in 1...14 {
                if let e = z.advance(at: now + Double(i)/120) { check(e.amount > 0) }
            }
            check(z.finish()?.phase == .end && z.finish() == nil)
            _ = z.turn(2, now: 2, reverse: true)
            _ = z.advance(at: now + 1)
            check(z.finish()?.phase == .end && !z.changing && z.advance(at: 2.18) == nil)
        }
        var z = Zoom()
        for t in [Double.nan, .infinity, -.infinity] { check(z.turn(1, now: t, reverse: true).isEmpty) }
        _ = z.turn(1, now: 1, reverse: false)
        check(z.advance(at: 1.092) == nil && !z.changing)
        _ = z.turn(1, now: 2, reverse: false)
        check(z.turn(1, now: 2.100, reverse: false).last!.amount == -Zoom.notch * 0.18)
        check(z.turn(1, now: 1.5, reverse: true).map(\.phase) == [.end, .begin, .change])
        var pace = ZoomPacing()
        check(pace.summary.isEmpty && !pace.dirty)
        pace.received()
        pace.blocked()
        check(pace.dirty)
        let blocked = pace.read()
        check(!pace.dirty && blocked.0.contains("1 次 · 0 步") && blocked.1.contains("1 次输入"))
        pace = ZoomPacing()
        for i in 0..<3 {
            pace.received()
            pace.began(afterScroll: i == 0)
            for j in 0..<6 { pace.sent(at: Double(i) + Double(j)/120, more: j != 5) }
            pace.stop()
            pace.ended()
        }
        check(pace.summary.contains("18 步") && pace.summary.contains("8.33"))
        check(pace.dirty)
        let totals = pace.read()
        check(totals.1.contains("开始 3 次，结束 3 次") && totals.1.contains("1 次接续") && !pace.dirty)
        pace = ZoomPacing()
        check(pace.read().0.isEmpty)
        print("滚轮 151 组反转、151 组中断、暂停、时钟倒退及间隔统计通过")
    }

    static func target() {
        var guardrail = GestureTarget()
        var checks = 0, front = true, hit = true, id = 1
        func available(_ t: Double, locked: Bool = true, start: Bool = false) -> Bool {
            guardrail.allows(session: id, now: t, locked: locked, beginning: start,
                             front: { front }, hit: { checks += 1; return hit })
        }
        for i in 0..<240 { check(available(Double(i)/240, start: i == 0)) }
        let total = checks
        check((48...61).contains(total))
        check(available(1, start: true))
        front = false
        check(!available(1.001))
        front = true; hit = false
        check(!available(1.002))
        hit = true
        check(available(1.003))
        hit = false
        check(!available(1.004, start: true))
        hit = true
        check(available(1.005))
        id += 1; hit = false
        check(!available(1.006))
        hit = true
        check(available(1.007))
        hit = false
        check(!available(1.008, locked: false))
        hit = true
        check(available(1.009))
        guardrail.invalidate()
        hit = false
        check(!available(1.010))
        hit = true
        check(available(1.011))
        hit = false
        check(!available(1.028))
        check(!available(.nan))
        check(!guardrail.allows(session: id, now: 2, locked: true, beginning: true,
                                front: { front }, hit: { front = false; return true }))
        print("锁定鼠标 240 个连续输入核对窗口 \(total) 次，失焦、窗口变化、起始、鼠标切换及过期检查通过")
    }
}
