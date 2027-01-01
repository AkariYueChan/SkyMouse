import Foundation

// Test the real motion and delivery code with a simulated busy run loop.
// Integers are microseconds from the start of a synthetic two-second path.
// No cursor, key, window, or game data is read and no events are posted.
@main
enum PacingTests {
    struct Results {
        var checks = 0, posts = 0, clustered = 0, segments = 0
        var delta = 0, largest = 0
        var valid = true

        mutating func add(_ other: Self) {
            checks += other.checks
            posts += other.posts
            clustered += other.clustered
            segments += other.segments
            valid = valid && other.valid
        }
    }

    static func simulate(hz: Int, offset: Int, paced: Bool, hitCosts: [Int]) -> Results {
        var d = Delivery(), m = Motion(), gate = GestureTarget(), result = Results()
        var input = 0, timer = offset, busy = 0, lastPost = -1_000_000
        var paired = false
        func stamp(_ index: Int) -> Int { index < 2 * hz ? index * 1_000_000 / hz : Int.max }
        // A run-loop delay collects device reports. Deliver all the movement
        // in one call, just as the input bridge combines the pending axes.
        while min(stamp(input), timer) < 2_220_000 {
            let t = max(busy, min(stamp(input), timer))
            let now = Double(t) / 1e6
            var emit = false
            if stamp(input) <= t {
                let first = input
                while stamp(input) <= t { input += 1 }
                let amount = Double(input - first) * 600 / Double(hz)
                m.add(dx: amount, dy: 0)
                emit = d.offer(dx: amount, dy: 0, now: now, paced: paced)
            }
            if timer <= t {
                repeat { timer += 4167 } while timer <= t
                if !emit { emit = !d.hasPending || d.drain(now: now, paced: paced) }
            }
            if !emit { continue }
            let pulses = m.tick(now: now, fast: true, continuous: paced)
            guard !pulses.isEmpty else { continue }
            let ok = gate.allows(session: 1, now: now, locked: paced,
                                 beginning: pulses.contains { $0.phase == .began },
                                 front: { true }, hit: {
                busy = t + hitCosts[result.checks % hitCosts.count]
                result.checks += 1
                return true
            })
            precondition(ok)
            let post = max(t, busy)
            for pulse in pulses {
                if pulse.phase == .ended {
                    result.valid = result.valid && paired && pulse.x == 0 && pulse.y == 0
                    paired = false
                    continue
                }
                if pulse.phase == .began {
                    result.valid = result.valid && !paired
                    result.segments += 1
                    paired = true
                }
                result.valid = result.valid && paired && pulse.x < 0 && pulse.y == 0
                if post - lastPost < 2000 { result.clustered += 1 }
                result.largest = max(result.largest, -Int(pulse.x))
                result.delta -= Int(pulse.x)
                result.posts += 1
                if paced { d.posted(at: Double(post)/1e6) }
                lastPost = post
            }
        }
        result.valid = result.valid && !paired && !d.hasPending && result.segments == 1
        return result
    }

    static func main() {
        var count = 0, baseline = Results(), current = Results()
        for costs in [[0], [500], [1000, 2500, 4000], [300, 8000, 1450, 4600],
                      [12500, 4800, 500, 8100], [16666, 800, 2500, 600, 400]] {
            for hz in [125, 240, 500, 1000, 2000, 4000, 8000] {
                for phase in stride(from: 0, to: 4167, by: 223) {
                    let a = simulate(hz: hz, offset: phase, paced: false, hitCosts: costs)
                    let b = simulate(hz: hz, offset: phase, paced: true, hitCosts: costs)
                    guard b.valid && b.clustered == 0 && b.delta == 1200 else {
                        print("FAIL", costs, hz, phase, b)
                        exit(1)
                    }
                    baseline.add(a)
                    current.add(b)
                    count += 1
                }
            }
        }
        precondition(current.checks < baseline.checks && baseline.clustered > 0)
        print("窗口检查阻塞模拟 \(count) 组，位移总量、方向和手势收尾通过")
        print("核对次数 \(baseline.checks) → \(current.checks)，发送次数 \(baseline.posts) → \(current.posts)，间隔小于 2 ms 的相邻发送 \(baseline.clustered) → \(current.clustered)")
    }
}
