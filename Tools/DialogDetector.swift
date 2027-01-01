import CoreGraphics

// The game's confirmation panel has a dim X and a brighter check on the
// same baseline. Look only at their geometry, never the question or answer.
enum DialogDetector {
    static func matches(_ image: CGImage) -> Bool {
        MenuDetector.classify(image) == .dialog
    }

    static func matches(width w: Int, height h: Int, rowBytes: Int, bytes: UnsafePointer<UInt8>) -> Bool {
        let minimum = max(20, h * 8 / 100)
        let maximum = min(h * 14 / 100, w / 4)
        guard minimum <= maximum else { return false }

        @inline(__always) func light(_ x: Int, _ y: Int) -> Int {
            let i = y * rowBytes + 4 * x
            return (Int(bytes[i]) + 2 * Int(bytes[i+1]) + Int(bytes[i+2])) >> 2
        }

        // At the reference size the marks are 335 units apart. Use this
        // spacing to scale each stroke independently of title-bar height.
        for gap in minimum...maximum {
            let left = w / 2 - gap, right = w / 2 + gap
            let scale = Double(gap) / 167.5
            func units(_ n: Int) -> Int { Int((Double(n) * scale).rounded()) }
            let side = units(20), mid = units(12), inner = units(6)
            let y0 = h * 51 / 100, y1 = h * 76 / 100
            for y in y0...y1 {
                let center = light(left, y)
                guard center >= 118,
                      light(left - side, y) < center - 53,
                      light(left + side, y) < center - 53,
                      light(left, y - side) < center - 53,
                      light(left, y + side) < center - 53 else { continue }
                var hits = 0
                for d in [inner, mid, side] {
                    if light(left - d, y - d) >= 107 { hits += 1 }
                    if light(left + d, y - d) >= 107 { hits += 1 }
                    if light(left - d, y + d) >= 107 { hits += 1 }
                    if light(left + d, y + d) >= 107 { hits += 1 }
                }
                guard hits >= 10 else { continue }
                // Test both arms and the clear space above the short arm.
                // ±1 pixel handles rounding of mirrored centres on Retina.
                for x in (right - 1)...(right + 1) {
                    guard light(x - side, y - side) < 105,
                          light(x + side, y + side) < 105,
                          light(x, y - mid) < 105 else { continue }
                    var short = 0, long = 0
                    for (a,b) in [(-25,0), (-19,8), (-12,16), (-5,23)] {
                        if light(x + units(a), y + units(b)) >= 128 { short += 1 }
                    }
                    for (a,b) in [(1,16), (7,7), (14,-3), (21,-13), (28,-23)] {
                        if light(x + units(a), y + units(b)) >= 128 { long += 1 }
                    }
                    if short >= 3 && long >= 4 {
                        // The pair sits inside two shaded buttons, not just
                        // two bright marks crossing a high-contrast scene.
                        let radius = units(39)
                        var dim = 0
                        for cx in [left, x] {
                            if light(cx-radius, y) < 118 { dim += 1 }
                            if light(cx+radius, y) < 118 { dim += 1 }
                            if light(cx, y-radius) < 118 { dim += 1 }
                            if light(cx, y+radius) < 118 { dim += 1 }
                        }
                        if dim >= 6 { return true }
                    }
                }
            }
        }
        // The older friendship tree opens a wider pair of buttons around
        // mid-height. A golden line of question text above those buttons can
        // otherwise be mistaken for the wing and re-lock during confirmation.
        let oldMin = max(24, h * 140 / 1000), oldMax = min(w / 4, h * 203 / 1000)
        guard oldMin <= oldMax else { return false }
        for gap in oldMin...oldMax {
            let lx = w / 2 - gap, rx = w / 2 + gap
            let arm = max(4, Int((Double(gap) * 0.142).rounded()))
            let radius = max(1, gap / 67)
            let pad = gap * 31 / 100
            for y in (h * 49 / 100)...(h * 56 / 100) {
                let centre = light(lx,y)
                guard centre > 119,
                      light(lx-arm,y) < centre-36, light(lx+arm,y) < centre-36,
                      light(lx,y-arm) < centre-36, light(lx,y+arm) < centre-36 else { continue }
                // Warm ivory or neutral strokes. A patch of sun on green
                // grass may make the same crossing, but not the same colour
                // and dark button interiors. Works with RGBA and BGRA.
                let i = y * rowBytes + 4 * lx
                let a = Int(bytes[i]), b = Int(bytes[i+2]), g = Int(bytes[i+1])
                guard g <= max(a,b) + 5 && g >= min(a,b) - 5 else { continue }
                let limit = max(112, centre * 68 / 100)
                func stroke(_ x: Int, _ row: Int) -> Bool {
                    if light(x,row) >= limit { return true }
                    for d in 1...radius {
                        if light(x-d,row) >= limit || light(x+d,row) >= limit ||
                            light(x,row-d) >= limit || light(x,row+d) >= limit { return true }
                    }
                    return false
                }
                var crosses = 0
                for d in [arm / 2, arm] {
                    for sign in [-1,1] {
                        if stroke(lx + sign*d,y-d) { crosses += 1 }
                        if stroke(lx + sign*d,y+d) { crosses += 1 }
                    }
                }
                guard crosses >= 7, light(rx-arm,y-arm) < 113, light(rx+arm,y+arm) < 113,
                      light(rx,y-arm) < 113 else { continue }
                var tick = 0
                for (dx,dy) in [(-12,0),(-9,4),(-5,9),(-2,11),(1,6),(5,0),(8,-6),(11,-11)] {
                    if stroke(rx + dx * arm / 11, y + dy * arm / 11) { tick += 1 }
                }
                guard tick >= 7 else { continue }
                var shaded = 0
                for x in [lx,rx] {
                    if light(x-pad,y) < 119 { shaded += 1 }
                    if light(x+pad,y) < 119 { shaded += 1 }
                    if light(x,y-pad) < 119 { shaded += 1 }
                    if light(x,y+pad) < 119 { shaded += 1 }
                }
                guard shaded >= 7 else { continue }
                var rim = 0
                for x in [lx,rx] {
                    for dx in [-pad,0,pad] {
                        for dy in [-pad,pad] {
                            if light(x+dx,y+dy) < min(120,centre-26) { rim += 1 }
                        }
                    }
                }
                if rim >= 10 { return true }
            }
        }
        return false
    }
}
