import CoreGraphics
import CoreVideo

enum MenuCue: Equatable {
    case play, menu, chat, dialog, friends, actions, uncertain
    var identifiablePanel: Bool { self == .dialog || self == .chat || self == .friends || self == .actions }
}

// Carry only which UI pattern matched. A complete four-cap friend layout
// is distinct from an inferred tree, which always needs frame confirmation.
struct PanelReading {
    let cue: MenuCue
    let friendKeys: Bool
    let returnCue: MenuCue
    init(_ cue: MenuCue, friendKeys: Bool = false, returnCue: MenuCue? = nil) {
        self.cue = cue
        self.friendKeys = friendKeys
        self.returnCue = returnCue ?? cue
    }
}

// The game's controller hints have a bright, rounded rim with dark lettering.
// Inspect shape and colour in small HUD regions only. Never recognise text.
enum MenuDetector {
    // ScreenCaptureKit provides an sRGB 32BGRA surface. Read its padded
    // scanlines directly. Do not create or retain an image of the window.
    static func classify(_ buffer: CVPixelBuffer, interaction: Bool = false, proactive: Bool = false) -> MenuCue? {
        read(buffer, strict: interaction || proactive)?.cue
    }

    static func read(_ buffer: CVPixelBuffer, strict: Bool, checkReturn: Bool = false) -> PanelReading? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard (320...4096).contains(w), (180...4096).contains(h),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              !CVPixelBufferIsPlanar(buffer), stride >= w * 4,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let pixels = Pixels(w: w, h: h, rowBytes: stride, blueFirst: true,
                            data: bytes.assumingMemoryBound(to: UInt8.self))
        let result = classify(pixels, strict: strict)
        // An isolated left hint can keep a cursor free but must never open
        // a menu on F. Only scan that small extra region while already free.
        if checkReturn && strict && (result.cue == .play || result.cue == .uncertain) &&
            pixels.playableContent().cap(x: 0.010...0.057, y: 0.935...0.994, ratio: 1.70, isolated: true) {
            return PanelReading(result.cue, returnCue: .menu)
        }
        return result
    }

    static func classify(_ image: CGImage, interaction: Bool = false, proactive: Bool = false) -> MenuCue {
        let w = image.width, h = image.height
        guard (320...4096).contains(w), (180...4096).contains(h),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                  CGBitmapInfo.byteOrder32Big.rawValue), let data = ctx.data else { return .uncertain }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return withExtendedLifetime(ctx) {
            let pixels = Pixels(w: w, h: h, rowBytes: 4*w, blueFirst: false,
                                data: data.assumingMemoryBound(to: UInt8.self))
            return classify(pixels, strict: interaction || proactive).cue
        }
    }

    private static func classify(_ frame: Pixels, strict: Bool) -> PanelReading {
        let pixels = frame.playableContent()
        if DialogDetector.matches(width: frame.w, height: frame.h, rowBytes: frame.rowBytes, bytes: frame.data) ||
            (pixels.h != frame.h && DialogDetector.matches(width: pixels.w, height: pixels.h,
                                                         rowBytes: pixels.rowBytes, bytes: pixels.data)) { return PanelReading(.dialog) }
        if pixels.touchKeyboard() { return PanelReading(.chat) }
        if pixels.actionTabs() { return PanelReading(.actions) }
        if pixels.friendHeader() { return PanelReading(.friends, friendKeys: true) }
        if pixels.actionGrid() { return PanelReading(.actions) }
        if pixels.friendBar() || pixels.stackedControls() { return PanelReading(.friends) }
        let legacyControls = pixels.treeControls()
        if legacyControls && pixels.panelEdge(near: pixels.w*65/100,tolerance: pixels.w/25,threshold: 8) {
            return PanelReading(.friends)
        }
        // Seated chat leaves the gold wing visible and has no lower-right
        // Back button. A single lower-left hint is not enough for F/G.
        if pixels.chatRow() { return PanelReading(.chat) }
        if pixels.cap(x: 0.920...0.988, y: 0.913...0.985, ratio: 1.70, wideInk: strict,
                      isolated: true, excludeFlight: true) ||
           (!strict && pixels.cap(x: 0.010...0.057, y: 0.935...0.994, ratio: 1.70, isolated: true)) ||
           (pixels.cap(x: 0.010...0.055, y: 0.46...0.57, ratio: 1) &&
            pixels.cap(x: 0.945...0.990, y: 0.46...0.57, ratio: 1)) { return PanelReading(.menu) }
        // A touch stick may remain visible behind a scrolling tree. An
        // interrupted connector must not pull the cursor out of that panel.
        let wing = pixels.wing() || pixels.emptyWing()
        guard wing || pixels.touchRing() else { return PanelReading(.uncertain) }
        if pixels.fadingDialog() { return PanelReading(.uncertain) }
        if legacyControls { return PanelReading(.uncertain) }
        if pixels.w > pixels.h*3/2, pixels.legacyRail() || pixels.hasTabLine(sliding: true) ||
            (pixels.panelEdge(near: pixels.w*65/100, tolerance: pixels.w/42, threshold: 10) &&
             pixels.sideSymbols()) {
            return PanelReading(.uncertain)
        }
        return PanelReading(.play)
    }

    struct Pixels {
        let w, h, rowBytes: Int
        let blueFirst: Bool
        let data: UnsafePointer<UInt8>
        @inline(__always) func light(_ x: Int, _ y: Int) -> Int {
            let i = y * rowBytes + x * 4
            return (Int(data[i]) + 2 * Int(data[i+1]) + Int(data[i+2])) >> 2
        }

        // Symmetric, solid black letterboxing only. A title bar, sky, fog
        // or a single dark foreground ledge must not change the HUD scale.
        func playableContent() -> Pixels {
            guard h >= 300 else { return self }
            func black(_ y: Int) -> Bool {
                // A corner mark may cross a letterbox. The centre and both
                // black bars still have to agree before changing HUD scale.
                for x in stride(from: w/8, to: w-w/8, by: w/20) where light(x,y) > 9 { return false }
                return true
            }
            let small = h/55
            guard black(0), black(small), black(h-1), black(h-1-small) else { return self }
            let stop = h/7
            var top = small, bottom = small
            while top < stop && black(top) { top += 1 }
            while bottom < stop && black(h-1-bottom) { bottom += 1 }
            guard top < stop, bottom < stop, abs(top-bottom) <= max(2,h/150) else { return self }
            return Pixels(w: w, h: h-top-bottom, rowBytes: rowBytes, blueFirst: blueFirst,
                          data: data.advanced(by: top*rowBytes))
        }

        // While switching between two menus, the confirm/cancel strokes
        // can vanish several frames before the centred dark box. Reject
        // the returning wing only when BOTH straight edges are visible.
        // This cue is never allowed to open a menu.
        func fadingDialog() -> Bool {
            let d = max(2,h/195), mid = w/2
            let low = max(20,h/4), high = min(mid-d-1,h*52/100)
            guard high >= low else { return false }
            for gap in stride(from: low, through: high, by: d) {
                let l = mid-gap, r = mid+gap
                var pairs = 0
                for row in 0..<12 {
                    let y = h*(33+3*row)/100
                    if light(l-d,y) > light(l+d,y)+7 && light(r+d,y) > light(r-d,y)+7 { pairs += 1 }
                    if row-pairs >= 1 { break }
                }
                if pairs >= 10 { return true }
            }
            return false
        }

        // A system overlay or an empty cape may hide the gold fan. On
        // the classic touch layout the sticks return to a fixed
        // position when the panel really closes. A coin, light or point
        // cannot match both the inner and outer edges around the circle.
        func touchRing() -> Bool {
            guard w >= h, h >= 260 else { return false }
            let size = max(8, h*41/1000), bevel = max(3, h/105)
            let offsets = [(100,0), (92,38), (71,71), (38,92), (0,100), (-38,92), (-71,71), (-92,38),
                           (-100,0), (-92,-38), (-71,-71), (-38,-92), (0,-100), (38,-92), (71,-71), (92,-38)]
            func ring(at center: Int) -> Bool {
                for cy in stride(from: h*739/1000, through: h*774/1000, by: max(1, h/410)) {
                    for r in stride(from: size - max(1,h/340), through: size + max(1,h/340), by: max(1,h/500)) {
                        var failed = 0
                        for (dx,dy) in offsets {
                            func value(_ distance: Int) -> Int {
                                light(center + dx*distance/100, cy + dy*distance/100)
                            }
                            let peak = max(value(r), max(value(r-1), value(r+1)))
                            if peak < value(r-bevel)+11 || peak < value(r+bevel)+11 {
                                failed += 1
                                if failed > 4 { break }
                            }
                        }
                        if failed <= 4 { return true }
                    }
                }
                return false
            }
            if ring(at: (5*w+3)/6) || ring(at: (w+3)/6) { return true }
            guard w > h*2 else { return false }
            if ring(at: w*818/1000) || ring(at: w*182/1000) ||
                ring(at: w*829/1000) || ring(at: w*169/1000) { return true }
            // The jump star can stay visible on snow after the thin rim
            // has faded. Match four tapered tips at the control's centre.
            let step = max(3,h/70)
            for x in w*814/1000...w*822/1000 {
                for y in h*746/1000...h*765/1000 {
                    let peak = light(x,y)
                    guard peak > 225, light(x-step,y) >= peak-22, light(x+step,y) >= peak-22,
                          light(x,y-step) >= peak-22, light(x,y+step) >= peak-22,
                          light(x-step,y-step) < peak-22, light(x-step,y+step) < peak-22,
                          light(x+step,y-step) < peak-22, light(x+step,y+step) < peak-22 else { continue }
                    return true
                }
            }
            return false
        }

        // Two staggered rows of bright, regularly spaced keys. No key face,
        // field, suggestions or entered characters are read.
        func touchKeyboard() -> Bool {
            guard w > h, h >= 250 else { return false }
            let step = Double(w)*0.081
            let side = Int(step * 0.28)
            func row(_ y: Int, first: Double, count: Int) -> Bool {
                var misses = 0
                for i in 0..<count {
                    let x = Int((Double(w)*first + step*Double(i)).rounded())
                    let gutter = min(light(x,y), min(light(x-1,y),light(x+1,y)))
                    let value = min(light(x-side,y),light(x+side,y))
                    if value < 222 || gutter < 120 || value < gutter+16 {
                        misses += 1
                        if misses > 2 { return false }
                    }
                }
                return true
            }
            for y in stride(from: h*56/100, through: h*64/100, by: max(2,h/100)) {
                if row(y, first: 0.176, count: 9) &&
                    row(y+h/10, first: 0.2165, count: 8) { return true }
            }
            return false
        }

        // Three aligned key caps (short, long, square). Distances are relative
        // to content height, so a different aspect ratio moves all three.
        func chatRow() -> Bool {
            let unit = min(Double(h), Double(w) * 0.78)
            let scale = unit / Double(w)
            let band = (1 - 0.037 * unit / Double(h))...(1 - 0.014 * unit / Double(h))
            guard cap(x: (0.020 * scale)...(0.046 * scale), y: band, ratio: 1.70),
                  cap(x: (0.109 * scale)...(0.161 * scale), y: band, ratio: 2.63) else { return false }
            return cap(x: (0.190 * scale)...(0.27 * scale), y: band, ratio: 1)
        }

        // In flight, Tab and Esc have the same size and rim. Tab is attached
        // to the bottom-right diagonal of the circular flight control. Test
        // the head, cape and dim interior together, never the label text.
        // This only rejects the one candidate. A real menu can coexist.
        func flightControl(nextTo x: Int, _ y: Int) -> Bool {
            let unit = min(h, w * 78 / 100)
            let dx = w - x, dy = h - y
            let near = unit*27/1000, far = unit*45/1000
            guard (near...far).contains(dx), (near...far).contains(dy),
                  abs(dx - dy) <= max(2, unit*7/1000) else { return false }
            let side = max(4, (unit*22+500)/1000)
            let lift = max(2, (unit*11+500)/1000)
            let skirt = max(1, unit/170)
            let shift = (unit*24+500)/1000
            // Rounding both the glyph and the key can move the sampled
            // centre by two pixels even at 900 × 506.
            let delta = max(2, (unit+110)/220)
            for cy in (y-shift-delta)...(y-shift+delta) {
                for cx in (x-shift-delta)...(x-shift+delta) {
                    guard cx >= side, cx+side < w, cy >= side, cy+side < h else { continue }
                    let head = light(cx,cy-lift)
                    let cape = max(light(cx,cy),light(cx,cy+skirt))
                    let mark = min(head,cape)
                    guard mark >= 132 else { continue }
                    let edge = mark - 32
                    // Stay clear of the overlaid key in the southeast quadrant.
                    let left = light(cx-side,cy-lift), right = light(cx+side,cy-lift)
                    guard left < edge, right < edge, light(cx-side,cy+skirt*2) < edge,
                          light(cx,cy+side) < edge else { continue }
                    let arm = max(1, lift/2)
                    let l = max(light(cx-arm,cy),light(cx-arm,cy+skirt))
                    let r = max(light(cx+arm,cy),light(cx+arm,cy+skirt))
                    if min(l,r) > edge-12 { return true }
                }
            }
            return false
        }

        func cap(x: ClosedRange<Double>, y: ClosedRange<Double>, ratio: Double,
                 wideInk: Bool = false, isolated: Bool = false, excludeFlight: Bool = false) -> Bool {
            let scale = min(Double(w) / 900, Double(h) / 500)
            let x0 = Int(Double(w) * x.lowerBound), x1 = Int(Double(w) * x.upperBound)
            let y0 = Int(Double(h) * y.lowerBound), y1 = Int(Double(h) * y.upperBound)
            // Scan the upper edge once. Only the rare bright edge candidates
            // need a search across all plausible key heights. Preserve the
            // exact centre bounds and two outside samples used by the rim test.
            let minHeight = max(6, Int(7 * scale), isolated ? (min(h,w*66/100)*15+999)/1000 : 0)
            let maxHeight = max(9, Int(16 * scale))
            let low = max(2, y0 - maxHeight/2), high = min(h-3, y1 - minHeight/2)
            guard minHeight <= maxHeight, low <= high, x0 >= 0, x1 < w else { return false }
            for a in low...high {
                for cx in x0...x1 {
                    let up = light(cx,a)
                    guard up >= 140, up - light(cx,a-2) > 18 else { continue }
                    for height in minHeight...maxHeight {
                        let cy = a + height/2, b = a + height - 1
                        if cy < y0 || cy > y1 || b + 2 >= h { continue }
                        let down = light(cx,b)
                        guard down >= 140, abs(up-down) < 53, down - light(cx,b+2) > 18 else { continue }
                        let width = Int((Double(height) * ratio).rounded())
                        let l = cx - width/2, r = l + width - 1
                        if l < 2 || r + 2 >= w { continue }
                        let left = light(l,cy), right = light(r,cy)
                        guard left > 138, right > 138,
                              left - light(l-2,cy) > 16, right - light(r+2,cy) > 16 else { continue }
                        let rim = (up + down + left + right) / 4
                        let d = width / 4
                        guard light(cx-d,a) > rim-37, light(cx+d,a) > rim-37,
                              light(cx-d,b) > rim-37, light(cx+d,b) > rim-37 else { continue }
                        var outside = 0
                        for col in [cx-d,cx,cx+d] {
                            if light(col,a-2) < rim-25 { outside += 1 }
                            if light(col,b+2) < rim-25 { outside += 1 }
                        }
                        for row in [cy-height/4,cy,cy+height/4] {
                            if light(l-2,row) < rim-25 { outside += 1 }
                            if light(r+2,row) < rim-25 { outside += 1 }
                        }
                        guard outside >= 9 else { continue }
                        // A partial glyph or reflection can contain a small
                        // rectangle. An isolated Esc cap needs a clear upper
                        // and lower perimeter, without connected strokes.
                        if isolated {
                            var above = 0, below = 0
                            for col in (l+1)..<r {
                                if min(light(col,a-1),light(col,a-2)) >= rim-24 { above += 1 }
                                if min(light(col,b+1),light(col,b+2)) >= rim-24 { below += 1 }
                            }
                            if max(above, below) >= max(2,width/6) { continue }
                        }
                        var ink = 0, paper = 0
                        var firstInk = r, lastInk = l
                        for row in (a+2)...(b-2) {
                            for col in (l+2)...(r-2) {
                                let brightness = light(col,row)
                                if brightness < rim-37 {
                                    ink += 1
                                    firstInk = min(firstInk, col)
                                    lastInk = max(lastInk, col)
                                }
                                // At a half-pixel offset the thin gaps between
                                // strokes are antialiased into the key face.
                                // Allow that only with a clean outer border.
                                if brightness > rim-(isolated && height >= 9 ? 34 : 24) { paper += 1 }
                            }
                        }
                        // Exclude a square F prompt even if antialiasing let
                        // a shorter rectangular scan fit through its middle.
                        if wideInk && (lastInk - firstInk + 1) * 5 < width * 2 { continue }
                        let area = (height-4) * (width-4)
                        if ink >= max(2, area / 14), paper >= area / 6 {
                            if excludeFlight && flightControl(nextTo: cx,cy) { continue }
                            return true
                        }
                    }
                }
            }
            return false
        }

        // A player may have no gold segments. One public reference shows a
        // small centre droplet and a red notification dot instead. Require
        // their relative position, size and clear edges together.
        func emptyWing() -> Bool {
            let mid = w / 2
            let unit = min(h, w * 3 / 4)
            let r = max(1, unit / 220)
            let margin = max(4, unit / 80)
            func red(_ x: Int, _ y: Int) -> Bool {
                let i = y * rowBytes + x * 4
                let rv = Int(data[i+(blueFirst ? 2 : 0)]), gv = Int(data[i+1])
                let bv = Int(data[i+(blueFirst ? 0 : 2)])
                return rv > 86 && rv > gv+38 && rv > bv+38
            }
            for y in max(margin+3, h/38)...max(margin+3, h/9) {
                // Use relative contrast while the game fades back in.
                let value = light(mid,y), edge = value - 42, interior = max(62, value * 3 / 5)
                let i = y * rowBytes + mid*4
                guard value >= 102, abs(Int(data[i])-Int(data[i+2])) < 38,
                      light(mid-r, y) > interior, light(mid+r-1, y) > interior,
                      light(mid, y-r) > interior, light(mid, y+r) > interior,
                      light(mid-margin, y) < edge, light(mid+margin, y) < edge,
                      light(mid, y-margin) < edge, light(mid, y+margin) < edge else { continue }
                for x in (mid+unit*27/1000)...(mid+unit*42/1000) {
                    for dotY in max(r, y-unit/65)...y {
                        if red(x,dotY), red(x-r,dotY), red(x+r,dotY), red(x,dotY+r),
                           !red(x-margin,dotY), !red(x+margin,dotY) { return true }
                    }
                }
            }
            return false
        }

        func wing() -> Bool {
            // The gold fan is centred above the player, with a variable title-bar inset.
            let mid = w / 2, span = max(6, w * 17 / 1000)
            let band = max(5, h / 34)
            var rows = [(Int, Int)](), left = 0, right = 0
            for y in (h / 48)...(h * 14 / 100) {
                var l = 0, r = 0
                for x in (mid-span)...(mid+span) {
                    let i = y * rowBytes + x * 4
                    let red = Int(data[i + (blueFirst ? 2 : 0)]), green = Int(data[i+1])
                    let blue = Int(data[i + (blueFirst ? 0 : 2)])
                    if red > 166 && green > 136 && red-blue > 49 && green-blue > 28 && red >= green-6 {
                        if x < mid { l += 1 } else { r += 1 }
                    }
                }
                left += l; right += r
                rows.append((l,r))
                if rows.count > band {
                    let old = rows[rows.count - band - 1]
                    left -= old.0; right -= old.1
                }
                let threshold = max(4, band * span / 17)
                if left >= threshold && right >= threshold {
                    // Exclude a broad golden wall or sunset extending past
                    // both sides of the normal fan at the same height.
                    var spill = 0
                    for yy in max(h/48, y-band+1)...y {
                        for x in [mid - 2*span, mid + 2*span] {
                            let i = yy * rowBytes + x*4
                            let r = Int(data[i+(blueFirst ? 2 : 0)]), g = Int(data[i+1])
                            let b = Int(data[i+(blueFirst ? 0 : 2)])
                            if r > 166 && g > 136 && r-b > 49 && g-b > 28 && r >= g-6 { spill += 1 }
                        }
                    }
                    if spill <= min(rows.count,band) { return true }
                }
            }
            return false
        }
    }
}
