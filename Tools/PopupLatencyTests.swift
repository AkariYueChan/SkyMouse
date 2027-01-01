import Foundation

// Run the real scheduling policy against reproducible, in-memory observations.
// The onset is the first instant when the symbols are recognisable, not the key
// press. Cost per request is an input to the simulation, not a hardware reading.
@main
enum PopupLatencyTests {
    private static func simulated(_ reason: ReturnPolicy.Reason, _ cue: MenuCue,
                                  visible: Double, cost: Double) -> Double {
        var start = 0.0
        var policy = ReturnPolicy(reason, expectedMenu: false)
        var request = policy.firstDelay
        for _ in 0..<30 {
            let ready = request + cost
            let result = policy.evaluate(request + 1e-9 >= visible ? cue : .play, elapsed: ready - start)
            switch result {
            case .keep:
                precondition(request + 1e-9 >= visible)
                return ready - visible
            case .retry(let offset):
                precondition(start + offset > ready)
                request = start + offset
            case .resume:
                start = max(ready, request + ReturnPolicy.watchInterval)
                policy = ReturnPolicy(.watch, expectedMenu: false)
                request = start
            }
        }
        preconditionFailure("面板出现后未得到确认")
    }

    // Before tuning, the safety check ran every ~200 ms and panel checks
    // every second safety check. F/G probes ran at 95, 210 and 410 ms.
    private static func baseline(triggered: Bool, visible: Double, cost: Double) -> Double {
        let start = triggered ? [0.095, 0.210, 0.410].first { $0 >= visible }! : 0.400
        return start + 2 * cost + 0.060 - visible
    }

    private static func summary(_ delays: [Double]) -> String {
        let ordered = delays.sorted()
        let times = [ordered[(ordered.count - 1) / 2], ordered[(ordered.count * 95 + 99) / 100 - 1], ordered.last!]
        return times.map { String(format: "%.1f", $0 * 1000) }.joined(separator: "/")
    }

    static func main() {
        let cost = 0.012
        for triggered in [false, true] {
            let reason: ReturnPolicy.Reason = triggered ? .interaction : .watch
            let moments = (1...400).map { Double($0) / 1000 }
            let old = moments.map { baseline(triggered: triggered, visible: $0, cost: cost) }
            let new = moments.map { simulated(reason, .dialog, visible: $0, cost: cost) }
            precondition(new.max()! < (triggered ? 0.100 : 0.130) && new.max()! < old.max()!)
            print("\(reason) 模拟 \(moments.count) 个弹窗时刻，单次取帧及识别设为 12 ms，中位/P95/最大 ms：\(summary(old)) → \(summary(new))")
            for cue in [MenuCue.dialog, .menu, .chat] {
                for ms in [1, 4, 8, 12, 17, 25, 35, 50, 80, 125] {
                    for tick in 1...1200 {
                        let delay = simulated(reason, cue, visible: Double(tick) / 1000, cost: Double(ms) / 1000)
                        precondition(delay > 0 && delay < 0.530, "\(reason) \(cue) \(ms) \(tick) \(delay)")
                    }
                }
            }
        }
        print("自动与互动、延迟出现及不同取帧成本通过 72,000 项时序模拟")
    }
}
