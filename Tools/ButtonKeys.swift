// One key edge per physical button edge. The game measures the hold duration.
struct ButtonKeys {
    struct Stroke: Equatable {
        let code: UInt16
        let down: Bool
    }

    private(set) var fDown = false
    private var qDown = false

    mutating func update(usage: UInt32, down: Bool) -> Stroke? {
        switch usage {
        case 1 where fDown != down:
            fDown = down
            return Stroke(code: 3, down: down)
        case 2 where qDown != down:
            qDown = down
            return Stroke(code: 12, down: down)
        default:
            return nil
        }
    }

    // When the mouse is released a matching hardware up may never arrive.
    mutating func releaseAll() -> [Stroke] {
        var releases: [Stroke] = []
        if let f = update(usage: 1, down: false) { releases.append(f) }
        if let q = update(usage: 2, down: false) { releases.append(q) }
        return releases
    }
}
