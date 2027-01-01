// Offline tests. Times are seconds from the operation, not from the last frame.
@main
enum ReturnTests {
    typealias Reason = ReturnPolicy.Reason
    typealias Decision = ReturnPolicy.Decision

    private static func retryTime(_ decision: Decision, after elapsed: Double,
                                  line: UInt = #line) -> Double {
        guard case let .retry(next) = decision else {
            preconditionFailure("ReturnTests:\(line) 应继续检查，得到 \(decision)")
        }
        precondition(next.isFinite && next > elapsed && next <= 2,
                     "ReturnTests:\(line) 复查时间异常 \(elapsed) → \(next)")
        return next
    }

    // Drive the actual retry sequence, including a small capture cost. A late
    // callback must skip missed deadlines, never busy-loop or wait indefinitely.
    private static func settle(_ reason: Reason, expectedMenu: Bool, cue: MenuCue?) -> Decision {
        var policy = ReturnPolicy(reason, expectedMenu: expectedMenu)
        var next = policy.firstDelay
        precondition(next.isFinite && next >= 0)
        for _ in 0..<20 {
            let elapsed = next + 0.012
            let decision = policy.evaluate(cue, elapsed: elapsed)
            switch decision {
            case .keep, .resume: return decision
            case .retry: next = retryTime(decision, after: elapsed)
            }
        }
        preconditionFailure("\(reason) 在画面不变时复查次数过多")
    }

    private static func checkInteractions() {
        let samples: [([MenuCue?], Decision)] = [
            ([.menu, .play, .play], .resume),
            ([.menu, nil, .uncertain], .resume),
            ([.menu, .uncertain, .menu, .play], .resume),
            ([.menu, nil, .menu, nil], .resume),
            ([.menu, .play, .menu, .play], .resume),
            ([.menu, .menu], .keep),
            ([.play, .menu, .menu], .keep),
            ([.play, .play, .menu, .menu], .keep)
        ]
        let times = [0.10, 0.23, 0.44, 0.54]
        for (sequence, expected) in samples {
            var policy = ReturnPolicy(.interaction, expectedMenu: false)
            for (index, cue) in sequence.enumerated() {
                let decision = policy.evaluate(cue, elapsed: times[index])
                if index + 1 < sequence.count {
                    let next = retryTime(decision, after: times[index])
                    precondition(next <= times[index + 1], "互动确认采样过晚")
                } else {
                    precondition(decision == expected, "互动序列 \(sequence) 期望 \(expected)，得到 \(decision)")
                }
            }
        }
        print("通过 \(samples.count) 组 F/G 连续帧确认检查")
        for (time, alreadyOpen, wait) in [(0.03, false, 0.012), (0.30, true, 0.060),
                                         (0.49, false, 0.060), (0.55, false, 0.060)] {
            var policy = ReturnPolicy(.interaction, expectedMenu: alreadyOpen)
            let next = retryTime(policy.evaluate(.menu, elapsed: time), after: time)
            precondition(abs(next - time - wait) < 0.000001)
            precondition(policy.evaluate(.menu, elapsed: next) == .keep)
        }
    }

    static func main() {
        var tap = RecoveryTap()
        precondition(!tap.change(down: true, now: 0))
        precondition(!tap.change(down: false, now: 0.1))
        precondition(!tap.change(down: true, now: 0.2))
        precondition(tap.change(down: false, now: 0.3))
        precondition(!tap.change(down: true, now: 0.5))
        precondition(!tap.change(down: false, now: 0.9))
        precondition(!tap.change(down: true, now: 1))
        precondition(!tap.change(down: false, now: 1.05))
        tap.reset()
        precondition(!tap.change(down: true, now: 1.2))
        precondition(!tap.change(down: false, now: 1.3))
        for reason in [Reason.back, .click] {
            for expected in [true, false] {
                var quick = ReturnPolicy(reason, expectedMenu: expected)
                let first = quick.firstDelay
                precondition(first >= 0 && first < 0.05, "\(reason) 首帧等待过长")
                precondition(quick.evaluate(.play, elapsed: first) == .resume)

                // The old two-frame check could finish while the return hint
                // was still fading out. Keep checking until gameplay is visible.
                var slow = ReturnPolicy(reason, expectedMenu: expected)
                _ = retryTime(slow.evaluate(.menu, elapsed: first), after: first)
                _ = retryTime(slow.evaluate(.menu, elapsed: 0.45), after: 0.45)
                precondition(slow.evaluate(.play, elapsed: 0.70) == .resume)
                precondition(settle(reason, expectedMenu: expected, cue: .menu) == .keep)
            }
        }

        var nearby = ReturnPolicy(.interaction, expectedMenu: true)
        _ = retryTime(nearby.evaluate(.play, elapsed: 0.04), after: 0.04)
        precondition(nearby.evaluate(.play, elapsed: 0.55) == .resume)
        checkInteractions()
        var opened = ReturnPolicy(.optionClick, expectedMenu: false)
        let first = opened.firstDelay
        precondition(opened.evaluate(.menu, elapsed: first) == .keep)
        var flashed = ReturnPolicy(.optionClick, expectedMenu: false)
        let recheck = retryTime(flashed.evaluate(.play, elapsed: 0.020), after: 0.020)
        precondition(recheck <= 0.040 && flashed.evaluate(.play, elapsed: recheck + 0.004) == .resume)
        var kept = ReturnPolicy(.optionClick, expectedMenu: false)
        _ = retryTime(kept.evaluate(.play, elapsed: 0.020), after: 0.020)
        precondition(kept.evaluate(.friends, elapsed: 0.042) == .keep)
        for expected in [true, false] {
            var timeout = ReturnPolicy(.back, expectedMenu: expected)
            precondition(timeout.evaluate(nil, elapsed: 2) == (expected ? .keep : .resume))
            precondition(settle(.click, expectedMenu: expected, cue: .uncertain) == .keep)
            precondition(settle(.click, expectedMenu: expected, cue: nil) == .keep)
        }
        precondition(settle(.motion, expectedMenu: true, cue: .play) == .resume)
        precondition(settle(.motion, expectedMenu: true, cue: .uncertain) == .keep)
        precondition(settle(.motion, expectedMenu: true, cue: .menu) == .keep)
        for cue in [MenuCue?.none, .uncertain, .menu, .play] {
            var interrupted = ReturnPolicy(.watch, expectedMenu: false)
            let confirmed = retryTime(interrupted.evaluate(.dialog, elapsed: 0.04), after: 0.04)
            precondition((0.056...0.065).contains(confirmed))
            precondition(interrupted.evaluate(cue, elapsed: 0.13) == .resume)
            precondition(settle(.watch, expectedMenu: false, cue: cue) == (cue == .menu ? .keep : .resume))
        }
        for reason in Reason.allCases {
            precondition(settle(reason, expectedMenu: false, cue: .dialog) == .keep)
            precondition(settle(reason, expectedMenu: false, cue: .chat) == .keep)
            precondition(settle(reason, expectedMenu: false, cue: .friends) == .keep)
            precondition(settle(reason, expectedMenu: false, cue: .actions) == .keep)
            for cue in [MenuCue?.none, .uncertain, .menu, .play, .dialog, .chat, .friends, .actions] {
                _ = settle(reason, expectedMenu: true, cue: cue)
            }
        }
        for reason in [Reason.back, .click] {
            var closing = ReturnPolicy(reason, expectedMenu: false)
            _ = retryTime(closing.evaluate(.dialog, elapsed: 0.04), after: 0.04)
            precondition(closing.evaluate(.play, elapsed: 0.12) == .resume)
        }
        var stale = ReturnPolicy(.watch, expectedMenu: false)
        _ = retryTime(stale.evaluate(.dialog, elapsed: 0.32), after: 0.32)
        precondition(stale.evaluate(.dialog, elapsed: 2) == .resume)
        var rechecks = 0
        for reason in [Reason.watch, .activation, .interaction] {
            for (expected, pause) in [(MenuCue.dialog, 0.020), (.chat, 0.032), (.menu, 0.060), (.actions, 0.020), (.friends, 0.020)] {
                for next in [MenuCue?.none, .menu, .chat, .dialog, .play, .uncertain, .actions, .friends] {
                    var test = ReturnPolicy(reason, expectedMenu: false)
                    let when = retryTime(test.evaluate(expected, elapsed: 0.05), after: 0.05)
                    let wait = reason == .interaction && expected == .menu ? 0.012 : pause
                    precondition(abs(when - 0.05 - wait) < 0.00001)
                    let decision = test.evaluate(next, elapsed: when + 0.01)
                    precondition((decision == .keep) == (next == expected))
                    var late = ReturnPolicy(reason, expectedMenu: false)
                    _ = late.evaluate(expected, elapsed: 0.04)
                    precondition(late.evaluate(next, elapsed: 1.9) != .keep)
                    rechecks += 2
                }
            }
        }
        print("弹窗、聊天、好友栏、动作栏及普通提示的分级复查、混合帧和超时结果通过 \(rechecks) 项")
        print("确认弹窗双帧、自动出现、消失、切回游戏、缺帧及过期结果检查通过")
        for reason in [Reason.motion, .click, .back, .modifier] {
            var protected = ReturnPolicy(reason, expectedMenu: true, protectChat: true)
            _ = retryTime(protected.evaluate(.play, elapsed: 0.07), after: 0.07)
            precondition(protected.evaluate(.chat, elapsed: 0.17) != .resume)
            var closed = ReturnPolicy(reason, expectedMenu: true, protectChat: true)
            _ = retryTime(closed.evaluate(.play, elapsed: 0.08), after: 0.08)
            precondition(closed.evaluate(.play, elapsed: 0.20) == .resume)
        }
        print("聊天与光翼同屏、偶发缺失和双帧恢复检查通过")
        print("Esc 与点击返回、延迟动画、普通互动、缺帧和复查上限检查通过")
    }
}
