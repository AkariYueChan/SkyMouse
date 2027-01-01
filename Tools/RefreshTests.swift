import Foundation
import CoreGraphics

// Synthetic, deterministic clocks only. No application events, images or
// device handles. Reuse the exact formatter and scheduling state machine.
@main
enum RefreshTests {
    static func check(_ value: Bool, line: Int = #line) {
        guard value else { print("刷新/手势检查失败，行 \(line)"); exit(1) }
    }
    static func runClock(screen: Int, device: Int, phase: Int, gap: Bool, linked: Bool) -> Double {
        var gate = RefreshGate()
        var motion = Motion()
        var channels = GestureChannel()
        var earliest: Double?
        var maxAge = 0.0, sent = -Double.infinity
        var movedX = 0, movedY = 0, emitted = 0
        var start = 0, end = 0, report = 0, callback = phase, timer = 0
        func emit(_ time: Double) {
            if let earliest { maxAge = max(maxAge, time - earliest) }
            earliest = nil
            for pulse in motion.tick(now: time, continuous: true) {
                for output in channels.turn(pulse, independent: false) {
                    guard case .turn(let p) = output else { check(false); return }
                    channels.posted(output)
                    if p.phase == .ended { end += 1; continue }
                    check(time - sent >= 0.004 - 1e-9)
                    if p.phase == .began { start += 1 }
                    gate.posted(at: time)
                    sent = time
                    movedX += Int(p.x)
                    movedY += Int(p.y)
                    emitted += 1
                }
            }
        }
        while timer < 1_200_000 {
            let input = report < device ? (report * 1_000_000 / device) : Int.max
            let t = min(timer, min(input, callback))
            let now = Double(t) / 1_000_000
            if t == input {
                report += 1
                if earliest == nil { earliest = now }
                motion.add(dx: 720/Double(device), dy: -120/Double(device))
                if gate.offer(at: now) { emit(now) }
            }
            if t == callback {
                callback += 1_000_000 / screen
                if linked && !(gap && (350_000..<530_000).contains(t)), gate.frame(at: now) { emit(now) }
            }
            if t == timer {
                timer += 8333
                let ready = gate.timer(at: now, linked: linked)
                if ready || (!gate.waiting && motion.scrolling) { emit(now) }
            }
        }
        check(movedX == -720 && movedY == -120 && start == 1 && end == 1)
        check(emitted <= 160 && !gate.awake && !gate.waiting && earliest == nil && channels.active == .idle)
        check(maxAge < 0.0215 && gate.starts == 1)
        if !linked || gap { check(gate.fallbacks > 0) }
        if !linked { check(gate.frames == 0) }
        return maxAge
    }

    static func order() {
        typealias Packet = GestureChannel.Packet
        var count = 0, escaped = 0
        // All prefixes can end with interruption: a focus change can
        // occur even between a contact's begin and first changed event.
        for independent in [false,true] {
            for sequence in 0..<46_656 {  // 6^6
                var s = sequence
                var channel = GestureChannel()
                var active = GestureChannel.Contact.idle
                var x = 0, expectedX = 0, zoom = 0.0, expectedZoom = 0.0
                func send(_ packets: [Packet]) {
                    check(packets.count <= 3)
                    for event in packets {
                        switch event {
                        case .independent(let p):
                            check(active == .idle && independent && p.x == 1)
                            x += Int(p.x)
                        case .turn(let p):
                            check(!independent)
                            if p.phase == .ended {
                                check(active == .turn && p.x == 0 && p.y == 0)
                                active = .idle
                            } else {
                                check(p.phase == .began ? active == .idle : active == .turn)
                                active = .turn
                                x += Int(p.x)
                            }
                        case .pinch(let p):
                            switch p.phase {
                            case .begin: check(active == .idle && p.amount == 0); active = .pinch
                            case .change: check(active == .pinch); zoom += p.amount
                            case .end: check(active == .pinch && p.amount == 0); active = .idle
                            }
                        }
                        channel.posted(event)
                        check(channel.active == active)
                        var interrupted = channel
                        if let end = interrupted.end {
                            check(end == GestureChannel.turnEnd || end == GestureChannel.pinchEnd)
                            interrupted.posted(end)
                            escaped += 1
                        }
                        check(interrupted.end == nil && interrupted.active == .idle)
                    }
                }
                for _ in 0..<6 {
                    switch s % 6 {
                    case 0,1:
                        expectedX += 1
                        send(channel.turn(Pulse(x: 1, y: -1, phase: s % 6 == 0 ? .began : .changed), independent: independent))
                    case 2: send(channel.turn(Pulse(x:0, y:0, phase:.ended), independent: independent))
                    case 3: send(channel.pinch(Zoom.Sample(phase: .begin, amount: 0)))
                    case 4:
                        expectedZoom += 0.015
                        send(channel.pinch(Zoom.Sample(phase: .change, amount: 0.015)))
                    default: send(channel.pinch(Zoom.Sample(phase: .end, amount: 0)))
                    }
                    s /= 6
                }
                if let end = channel.end { send([end]) }
                check(channel.active == .idle && channel.end == nil)
                check(x == expectedX && zoom == expectedZoom)
                count += 1
            }
        }
        print("转向和捏合交错 \(count) 组，\(escaped) 个中断位置，未重叠，位移与缩放总量一致，均能成对收尾")
    }
    static func simultaneous() {
        var groups = 0
        for independent in [false,true] {
            for speed in [60,90,120] {
                for offset in 0..<25 {
                    for reverse in [false,true] {
                        var channel = GestureChannel(), z = Zoom(), m = Motion()
                        var distance = 0, sum = 0.0, turns = 0
                        func output(_ packets: [GestureChannel.Packet]) {
                            for packet in packets {
                                switch packet {
                                case .turn(let p), .independent(let p): distance += Int(p.x)
                                case .pinch(let p): sum += p.amount
                                }
                                channel.posted(packet)
                            }
                        }
                        for i in 0..<1400 {
                            let time = Double(i)/1000
                            if i < 1000, i % 50 == offset {
                                turns += 1
                                for sample in z.turn(1, now:time, reverse:reverse) { output(channel.pinch(sample)) }
                            }
                            if let d = z.deadline, time >= d, let end = z.finish() { output(channel.pinch(end)) }
                            if i.isMultiple(of: 8), let sample = z.advance(at: time) { output(channel.pinch(sample)) }
                            if i < 1000 && i.isMultiple(of: 2) { m.add(dx: -1, dy: 0) }
                            if (i * speed) % 1000 < speed {
                                for p in m.tick(now: time, continuous: true) { output(channel.turn(p,independent:independent)) }
                            }
                        }
                        check(channel.active == .idle && distance == 500)
                        check(turns == 20 && abs(sum - (reverse ? 1.3 : -1.3)) < 1e-8)
                        groups += 1
                    }
                }
            }
        }
        print("边转边缩放 \(groups) 组，60、90、120 Hz，正反向均通过")
    }

    static func main() {
        var groups = 0, worst = 0.0
        for display in [30, 48, 60, 80, 90, 100, 120] {
            for device in [125, 240, 250, 500, 1000, 2000, 4000, 8000] {
                for offset in stride(from: 0, to: 8333, by: 659) {
                    for (gap,link) in [(false,true),(true,true),(false,false)] {
                        worst = max(worst, runClock(screen: display, device: device, phase: offset, gap: gap, linked: link))
                        groups += 1
                    }
                }
            }
        }
        var gate = RefreshGate()
        check(!gate.offer(at: .nan))
        check(gate.offer(at: 0))
        gate.posted(at: 0)
        check(!gate.offer(at: 0.001))
        gate.pause()
        check(!gate.frame(at: 0.02) && !gate.timer(at: 0.021, linked: false) && !gate.awake)
        check(gate.offer(at: 0.022))
        print(String(format:"刷新节奏 %d 组，含低刷新、回调中断和停用，首包直送，模拟最大等待 %.2f ms", groups, worst*1000))
        order()
        simultaneous()
    }
}
