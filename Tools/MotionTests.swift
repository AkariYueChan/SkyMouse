import CoreGraphics

@main
enum MotionTests {
    static func main() {
        let end = Pulse(x: 0, y: 0, phase: .ended)
        var checks = 0
        func expect(_ actual: [Pulse], _ expected: [Pulse], line: UInt = #line) {
            precondition(actual == expected, "MotionTests.swift:\(line) — \(actual), expected \(expected)")
            checks += 1
        }

        var motion = Motion()
        expect(motion.tick(now: 0), [])
        motion.add(dx: 3, dy: 2)
        motion.add(dx: 2, dy: -1)
        expect(motion.tick(now: 1), [Pulse(x: -5, y: 1, phase: .began)])
        motion.add(dx: -3, dy: -2)
        expect(motion.tick(now: 2), [end, Pulse(x: 3, y: -2, phase: .began)])
        motion.add(dx: 0, dy: -6)
        expect(motion.tick(now: 2.01), [Pulse(x: 0, y: -6, phase: .changed)])
        motion.add(dx: 0, dy: 0)
        expect(motion.tick(now: 2.089), [])
        expect(motion.tick(now: 2.01 + 0.080), [end])
        expect(motion.tick(now: 2.2), [])
        expect(motion.finish(), [])

        motion.gain = 1.5
        motion.invertX = true
        motion.add(dx: 2, dy: 4)
        expect(motion.tick(now: 3), [Pulse(x: 3, y: 6, phase: .began)])
        motion.invertX = false
        motion.invertY = true
        motion.add(dx: 2, dy: 4)
        expect(motion.tick(now: 3.01), [Pulse(x: -3, y: -6, phase: .changed)])
        motion.add(dx: 4, dy: 5)
        expect(motion.finish(), [end])
        expect(motion.tick(now: 3.02), [])
        expect(motion.finish(), [])

        // 每隔多帧才有一个整数脉冲，仍属于同一段连续慢速动作。
        motion = Motion()
        var sumX = 0, sumY = 0, begins = 0
        for i in 0..<240 {
            motion.add(dx: 0.025, dy: -0.05)
            for pulse in motion.tick(now: Double(i) / 120) {
                precondition(pulse.phase != .ended && (pulse.x != 0 || pulse.y != 0))
                if pulse.phase == .began { begins += 1 }
                sumX += Int(pulse.x)
                sumY += Int(pulse.y)
            }
        }
        precondition(sumX == -6 && sumY == -12 && begins == 1)
        expect(motion.tick(now: 2.1), [end])

        motion.add(dx: 0.4, dy: 0.4)
        expect(motion.tick(now: 3), [])
        expect(motion.finish(), [])
        motion.add(dx: 0.4, dy: 0.4)
        expect(motion.tick(now: 3.01), [])
        motion.add(dx: 1, dy: 1)
        expect(motion.tick(now: 3.02), [Pulse(x: -1, y: 1, phase: .began)])
        motion.add(dx: 1.4, dy: 1.4)
        expect(motion.tick(now: 4), [end, Pulse(x: -1, y: 1, phase: .began)])
        expect(motion.finish(), [end])

        motion.add(dx: 400_000.7, dy: -1e40)
        expect(motion.tick(now: 5), [Pulse(x: -48, y: -48, phase: .began)])
        expect(motion.tick(now: 5.01), [])
        motion.add(dx: -1, dy: 1)
        expect(motion.tick(now: 5.02), [Pulse(x: 1, y: 1, phase: .changed)])
        motion.add(dx: .infinity, dy: .nan)
        expect(motion.tick(now: 5.03), [])
        expect(motion.tick(now: 5.11), [end])
        motion.add(dx: 1, dy: -1)
        motion.add(dx: -1, dy: 1)
        expect(motion.tick(now: 6), [])
        motion.gain = .nan
        motion.add(dx: 1, dy: 2)
        expect(motion.tick(now: 6.01), [])

        motion = Motion()
        motion.invertX = true
        motion.invertY = true
        motion.add(dx: 12, dy: -2)
        expect(motion.tick(now: 7, fast: true), [Pulse(x: 12, y: 2, phase: .began)])
        motion.add(dx: -10, dy: 1)
        expect(motion.tick(now: 7.002, fast: true), [Pulse(x: -10, y: -1, phase: .changed)])
        motion.add(dx: -200, dy: 60)
        expect(motion.tick(now: 7.002 + 1.0 / 240, fast: true), [Pulse(x: -24, y: -24, phase: .changed)])
        expect(motion.tick(now: 7.02, fast: true), [])
        expect(motion.tick(now: 7.04, fast: true), [end])
        expect(motion.tick(now: 7.05, fast: true), [])
        motion.add(dx: 1, dy: 0)
        expect(motion.tick(now: 7.2, fast: true), [Pulse(x: 1, y: 0, phase: .began)])
        motion.add(dx: 1, dy: -10)
        expect(motion.finish(), [end])
        expect(motion.tick(now: 7.21, fast: true), [])
        // Slow corrections and the gaps between HID reports on a busy
        // display must not restart a gesture or create movement at rest.
        for gap in [0.033, 0.040, 0.050, 0.065, 0.079] {
            var sustained = Motion(), summary = GestureSummary()
            var begins = 0, ends = 0, moves = 0
            for i in 0..<120 {
                let t = Double(i) * gap
                sustained.add(dx: 1, dy: 0)
                let events = sustained.tick(now: t, fast: true, continuous: true)
                for e in events {
                    summary.record(e.phase)
                    if e.phase == .began { begins += 1 }
                    if e.phase == .ended { ends += 1 }
                    moves += Int(e.x)
                }
                precondition(sustained.tick(now: t + 0.031, fast: true, continuous: true).isEmpty)
            }
            precondition(begins == 1 && ends == 0 && moves == -120)
            expect(sustained.tick(now: 120 * gap + 0.1, fast: true, continuous: true), [end])
            summary.record(.ended)
            precondition(summary.detail.contains("开始 1 次，更新 119 次，结束 1 次"))
            expect(sustained.finish(), [])
        }
        print("5 组 33–79 ms 间歇位移各 120 次，均为单个连续手势，停手不补位移")
        print("Motion：\(checks) 项脉冲检查与 240 帧慢速累积测试通过")
    }
}
