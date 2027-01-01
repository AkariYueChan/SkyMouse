import CoreGraphics

struct Pulse: Equatable {
    let x: Int32
    let y: Int32
    let phase: CGScrollPhase
}

// Aggregate counts only. No key states, coordinates or mouse data are kept.
struct GestureSummary {
    var locks = 0
    var releases = 0
    var recenters = 0
    var independent = 0
    private var starts = 0, changes = 0, ends = 0

    mutating func record(_ phase: CGScrollPhase) {
        if phase == .began { starts += 1 }
        else if phase == .ended { ends += 1 }
        else if phase == .changed { changes += 1 }
    }

    var detail: String {
        "上次锁定 \(locks) 次，临时释放 \(releases) 次，普通转换中途回中 \(recenters) 次。" +
        (independent > 0 ? "独立滚动 \(independent) 次。" :
            "转向手势开始 \(starts) 次，更新 \(changes) 次，结束 \(ends) 次。")
    }
}

struct Motion {
    var gain: Double = 1
    var invertX = false
    var invertY = false

    private static let idleInterval = 0.080
    private static let frameLimit = 48.0
    private static let end = Pulse(x: 0, y: 0, phase: .ended)

    // 分开保存尚未处理的位移与上次取整的余量。定时器停顿后只保留新位移。
    private var pendingX = 0.0
    private var pendingY = 0.0
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var lastInput: Double?
    private var active = false
    var scrolling: Bool { active }

    mutating func add(dx: Double, dy: Double) {
        guard gain.isFinite, gain > 0 else { return }
        let x = pendingX + dx * (invertX ? gain : -gain)
        let y = pendingY + dy * (invertY ? -gain : gain)
        if x.isFinite { pendingX = x }
        if y.isFinite { pendingY = y }
    }

    mutating func tick(now: Double, fast: Bool = false, continuous: Bool = false) -> [Pulse] {
        guard now.isFinite else { return finish() }
        var output: [Pulse] = []
        // Keep a single trackpad contact across brief gaps between reports.
        // This delays only the zero-delta end marker: no motion is predicted.
        let timeout = fast && !continuous ? 0.032 : Self.idleInterval
        if let last = lastInput, now < last || now >= last + timeout {
            if active { output.append(Self.end) }
            resetGesture()
        }
        guard pendingX != 0 || pendingY != 0 else { return output }
        // Preserve the 120 Hz mode's peak speed for closely spaced reports.
        var limit = Self.frameLimit
        if fast, let last = lastInput {
            limit = max(1, min(limit, Self.frameLimit * 120 * (now - last)).rounded())
        }
        lastInput = now
        let x = Self.quantize(pendingX, remainder: &remainderX, limit: limit)
        let y = Self.quantize(pendingY, remainder: &remainderY, limit: limit)
        pendingX = 0
        pendingY = 0
        guard x != 0 || y != 0 else { return output }
        output.append(Pulse(x: x, y: y, phase: active ? .changed : .began))
        active = true
        return output
    }

    mutating func finish() -> [Pulse] {
        let wasActive = active
        pendingX = 0
        pendingY = 0
        resetGesture()
        return wasActive ? [Self.end] : []
    }

    private mutating func resetGesture() {
        active = false
        lastInput = nil
        remainderX = 0
        remainderY = 0
    }

    private static func quantize(_ delta: Double, remainder: inout Double, limit: Double) -> Int32 {
        // 限幅后再计算余量，超出单帧上限的位移不顺延到下一帧。
        let value = min(limit, max(-limit, delta + remainder))
        let integer = value.rounded(.toNearestOrEven)
        remainder = value - integer
        return Int32(integer)
    }
}
