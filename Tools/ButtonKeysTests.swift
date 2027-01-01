@main
enum ButtonKeysTests {
    static func main() {
        var keys = ButtonKeys()
        let fDown = ButtonKeys.Stroke(code: 3, down: true)
        let fUp = ButtonKeys.Stroke(code: 3, down: false)
        let qDown = ButtonKeys.Stroke(code: 12, down: true)
        let qUp = ButtonKeys.Stroke(code: 12, down: false)

        for usage in [UInt32(0), 3, 4, .max] {
            precondition(keys.update(usage: usage, down: true) == nil)
            precondition(keys.update(usage: usage, down: false) == nil)
        }
        precondition(!keys.fDown && keys.releaseAll().isEmpty)

        // Two quick left clicks, a stray up and a duplicated report.
        for _ in 0..<2 {
            precondition(keys.update(usage: 1, down: true) == fDown)
            precondition(keys.fDown)
            precondition(keys.update(usage: 1, down: true) == nil)
            precondition(keys.update(usage: 1, down: false) == fUp)
            precondition(!keys.fDown)
            precondition(keys.update(usage: 1, down: false) == nil)
        }

        // Long right hold with repeated HID reports and an independent left tap.
        precondition(keys.update(usage: 2, down: true) == qDown)
        for _ in 0..<1000 { precondition(keys.update(usage: 2, down: true) == nil) }
        precondition(!keys.fDown)
        precondition(keys.update(usage: 1, down: true) == fDown)
        precondition(keys.update(usage: 1, down: false) == fUp)
        precondition(keys.update(usage: 2, down: false) == qUp)
        precondition(keys.releaseAll().isEmpty)

        // Menu, focus loss and device removal must release exactly the held keys.
        precondition(keys.update(usage: 2, down: true) == qDown)
        precondition(keys.releaseAll() == [qUp])
        precondition(keys.update(usage: 1, down: true) == fDown)
        precondition(keys.releaseAll() == [fUp])
        precondition(keys.update(usage: 1, down: true) == fDown)
        precondition(keys.update(usage: 2, down: true) == qDown)
        precondition(keys.releaseAll() == [fUp, qUp])
        precondition(!keys.fDown && keys.releaseAll().isEmpty)
        precondition(keys.update(usage: 1, down: false) == nil)
        precondition(keys.update(usage: 2, down: false) == nil)
        print("左键 F、右键 Q、长按、双键并用、重复报告和中断释放检查通过")
    }
}
