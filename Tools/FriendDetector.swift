// Local keyboard layout: Z and C flank the tabs. Q, Space and Esc form the
// footer. Use only the shape of the caps, never names, messages or labels.
extension MenuDetector.Pixels {
    // One early touch layout used a single centred column of shaded
    // buttons. Even if the scene flashes white, both the dimmed boundary
    // and the repeating button interiors must be present.
    func stackedControls() -> Bool {
        guard w > h*18/10, h >= 280 else { return false }
        let inset = h*42/1000, outside = h*70/1000, step = h*182/1000
        let delta = max(2,h/80)
        func slot(_ x: Int,_ y: Int) -> Bool {
            var sides = 0
            for offset in [-delta,0,delta] {
                if light(x-outside,y+offset) > light(x-inset,y+offset)+15 { sides += 1 }
                if light(x+outside,y+offset) > light(x+inset,y+offset)+15 { sides += 1 }
            }
            guard sides >= 4 else { return false }
            let low = max(light(x-inset,y), light(x+inset,y))
            var marks = 0
            for b in -2...2 {
                for a in -2...2 {
                    if light(x+a*delta,y+b*delta) > max(118,low+45) { marks += 1 }
                }
            }
            return marks >= 3
        }
        for x in stride(from: w*784/1000, through: w*805/1000, by: max(1,h/180)) {
            var count = 0
            for i in -2...2 {
                let y = h/2 + i*step
                if slot(x,y) { count += 1 }
                if count+2-i < 4 { break }
            }
            if count >= 4 && panelEdge(near: w*65/100, tolerance: w/90, threshold: 15, allSections: true) {
                return true
            }
        }
        return false
    }

    // On the classic interface the upper-right close control is accompanied
    // by a smaller help mark. Look for the four arms of the cross, its dim
    // gaps and a separate, compact mark with a dot on the same baseline.
    // Only a matching panel boundary may turn the pair into an opening.
    func treeControls() -> Bool {
        guard w > h*3/2, h >= 280 else { return false }
        let arm = max(3,(h*104+5000)/10000)
        let dot = max(1,arm/3)
        let pad = max(1,arm/4)
        func peak(_ x: Int, _ y: Int) -> Int {
            max(light(x,y),light(x-pad,y),light(x+pad,y),light(x,y-pad),light(x,y+pad))
        }
        for y in h*25/1000...h*58/1000 {
            for x in w*917/1000...w*937/1000 {
                let c = light(x,y)
                guard c >= 110,
                      light(x-arm,y) < c-39, light(x+arm,y) < c-39,
                      light(x,y-arm) < c-39, light(x,y+arm) < c-39 else { continue }
                // Latticework, bright clothing and translucent watermarks
                // can produce the four tips. The actual control has a
                // common dim surround, including beyond the four tips.
                let rim = 2*arm
                let surround = [light(x-rim,y),light(x+rim,y),light(x,y-rim),light(x,y+rim)]
                guard surround.filter({ $0 < min(108,c-48) }).count >= 3 else { continue }
                let floor = max(95,c*59/100)
                guard peak(x-arm,y-arm) >= floor, peak(x+arm,y-arm) >= floor,
                      peak(x-arm,y+arm) >= floor, peak(x+arm,y+arm) >= floor else { continue }
                for dx in h*68/1000...h*86/1000 {
                    let cx = x-dx, dy = arm*5/4
                    guard peak(cx,y+dy) >= floor, peak(cx,y-dy) >= floor,
                          peak(cx+arm/2,y-dot) >= floor,
                          light(cx-arm,y+dy) < c-31,light(cx+arm,y+dy) < c-31,
                          light(cx-arm,y) < c-31 else { continue }
                    return true
                }
            }
        }
        return false
    }

    // A tree trunk may present exactly the side boundary of an open panel.
    // Use two separated rows of luminous symbols to disambiguate a real
    // drawer from scenery while an otherwise valid wing is present.
    func sideSymbols() -> Bool {
        let step = max(2,h/165), radius = max(5,h/50)
        var first = Int.max
        for y in stride(from: h/5, to: h*7/10, by: step) {
            for x in stride(from: w*69/100, through: w*93/100, by: step) {
                let v = light(x,y)
                guard v >= 123, v > min(light(x-radius,y), light(x+radius,y))+32,
                      v > min(light(x,y-radius), light(x,y+radius))+28 else { continue }
                first = min(first,y)
                if y-first > h/10 { return true }
                break
            }
        }
        return false
    }

    // This thin line remains during an animation where the large bloom
    // over a newly unlocked action obscures the branches. It can prevent
    // re-locking, but is not allowed to open a menu on its own.
    func legacyRail() -> Bool {
        let d = max(3,h/105)
        for x in (w*936/1000)...(w*946/1000) {
            var missed = 0
            for row in 0..<22 {
                let y = h * (16 + row*3) / 100
                if light(x,y) < max(light(x-d,y),light(x+d,y)) + 10 {
                    missed += 1
                    if missed > 6 { break }
                }
            }
            if missed <= 6 { return true }
        }
        return false
    }

    func actionTabs() -> Bool {
        let unit = min(h,w*78/100)
        let size = Double(unit)/Double(w)
        let foot = (1-0.036*Double(unit)/Double(h))...(1-0.014*Double(unit)/Double(h))
        // The selected category in the five-column E drawer has a tall
        // bright stripe beside it. The friend tabs instead run horizontally.
        if cap(x: (1-0.049*size)...(1-0.019*size), y: foot, ratio: 1.70, wideInk: true),
           cap(x: (1-0.17*size)...(1-0.11*size), y: foot, ratio: 2.55, wideInk: true) {
            let bevel = max(2, unit/135)
            for x in (w-unit*63/1000)...(w-unit*49/1000) {
                var continuous = 0
                for y in stride(from: h/30, to: h*88/100, by: max(1,unit/120)) {
                    let peak = light(x,y)
                    if peak > 155 && peak > light(x-bevel,y)+32 && peak > light(x+bevel,y)+20 {
                        continuous += 1
                        if continuous >= 13 { return true }
                    } else { continuous = 0 }
                }
            }
        }
        guard w > h*19/10, h >= 245 else { return false }
        // Old four-column drawer. Three tabs, a close glyph, an underline
        // and several light emblems against a common dark background.
        let d = max(2,h/120)
        var symbols = 0, highlights = 0
        for cx in [733,792,851,926] {
            let mid = w*cx/1000
            var bright = 0, visible = 0, shade = 0
            for y in stride(from: h/40, to: h*80/1000, by: d) {
                for x in stride(from: mid-h/35, through: mid+h/35, by: d) {
                    let value = light(x,y)
                    if value > 140 { bright += 1 }
                    if value > 65 { visible += 1 }
                    if value < 55 { shade += 1 }
                }
            }
            if bright > 3 { highlights += 1 }
            if visible > 4 && shade > 12 { symbols += 1 }
        }
        guard highlights >= 3 || (symbols >= 3 && highlights >= 1) else { return false }
        return hasTabLine() && panelEdge(near: w*65/100, tolerance: w/46, threshold: 8)
    }

    // During a drawer-to-confirmation crossfade the selected underline can
    // outlive the side boundary. Its presence alone can delay returning to
    // gameplay, never trigger a release.
    func hasTabLine(sliding: Bool = false) -> Bool {
        guard w > h*19/10, h >= 245 else { return false }
        let d = max(2,h/120)
        let positions = sliding ?
            [733,792,851,744,803,862,755,814,873,766,825,884] : [733,792,851]
        for pos in positions {
            let x = w*pos/1000
            for y in h*78/1000...h*100/1000 {
                let step = max(2,h/110)
                let peak = light(x,y)
                guard peak >= 58 && peak > max(light(x,y-d),light(x,y+d))+18 else { continue }
                var hits = 0
                for k in -5...5 {
                    let q = x + k*step
                    let v = light(q,y)
                    if v >= 58 && v > max(light(q,y-d),light(q,y+d))+18 { hits += 1 }
                }
                if hits >= 9 {
                    let pad = max(step*9, w/30)
                    if [x-pad,x+pad].allSatisfy({ light($0,y) <= max(light($0,y-d),light($0,y+d))+12 }) {
                        return true
                    }
                }
            }
        }
        return false
    }

    // Require a long, consistent step across the panel boundary. Looking
    // only for repetition mistakes a sunlit lattice for a page of emotes.
    func panelEdge(near x0: Int, tolerance: Int, threshold: Int = 13, allSections: Bool = false) -> Bool {
        let d = max(2,h/150)
        guard x0-tolerance-d >= 0 && x0+tolerance+d < w else { return false }
        for x in stride(from: x0-tolerance, through: x0+tolerance, by: d) {
            var sections = 0, total = 0
            for group in 0..<4 {
                var samples = 0
                for step in 0..<6 {
                    let y = h * (10 + (6*group + step)*34/10) / 100
                    let inside = light(x+d,y)
                    if light(x-d,y) > inside+7 && (!allSections || inside < 164) { samples += 1 }
                }
                if samples >= 2 { sections += 1 }
                total += samples
                if total + 6*(3-group) < threshold { break }
            }
            if sections >= (allSections ? 4 : 3) && total >= threshold { return true }
        }
        return false
    }

    // The E menu and new friend panel share Q, Space and Esc. Check for
    // the action tiles first. Repeated light gaps separate the columns,
    // and multiple icons must be centred in distinct rows. This does not
    // depend on which actions are equipped or a particular background.
    func actionGrid() -> Bool {
        let unit = min(h, w * 78 / 100)
        guard unit >= 245 else { return false }
        func layout(_ last: Int, _ spacing: Int, _ count: Int, offset: Int = 58) -> Bool {
            let first = last - (count-1)*spacing
            guard spacing >= 14, first > w/3, last + spacing/2 < w else { return false }
            let inset = max(3, spacing * 21 / 100)
            let tolerance = max(1, spacing * 4 / 100)
            var dividers = 0
            for i in 1..<count {
                let x = first + spacing*i - spacing/2
                var clear = 0
                for row in 0..<40 {
                    let y = h * (7 + 2 * row) / 100
                    let middle = max(light(x-tolerance,y), max(light(x,y), light(x+tolerance,y)))
                    if middle > light(x-inset,y)+5 && middle > light(x+inset,y)+5 {
                        clear += 1
                    }
                }
                if clear >= 6 { dividers += 1 }
                if dividers + count - i - 1 < 2 { return false }
            }
            guard dividers >= 2, panelEdge(near: first - spacing*offset/100, tolerance: spacing/9,
                                           threshold: 14, allSections: true) else { return false }
            var lastRow = -spacing, rows = 0, icons = 0
            let centre = spacing/8, side = spacing * 34 / 100
            for y in stride(from: h/12, to: h - h/17, by: max(2,spacing/12)) {
                if y - lastRow < spacing*7/10 { continue }
                var hits = 0
                for i in 0..<count {
                    let x = first + i*spacing
                    let value = max(light(x,y), max(light(x-centre,y),light(x+centre,y)))
                    let left = light(x-side,y), right = light(x+side,y)
                    guard value > 134, value > left+40, value > right+40,
                          max(left,right) < 147 else { continue }
                    hits += 1
                }
                guard hits >= (count == 5 ? 3 : 2) else { continue }
                rows += 1
                icons += hits
                lastRow = y
                if rows >= 3 && icons >= (count == 5 ? 9 : 7) { return true }
            }
            // A dim or scrolling legacy grid still has the same two cell
            // gutters and the dark vertical boundary half a cell to the left.
            return count < 5 && rows >= 2 && icons >= 4
        }
        for size in [unit, unit*962/1000, unit*935/1000] {
            if layout(w - (size*122+500)/1000, (size*88+500)/1000, 5, offset: 77) { return true }
        }
        // Narrow captures can cut the rightmost cell and the Esc label in
        // half. Require a complete inset group plus its edge and separator,
        // not a single Q-shaped icon at the bottom of the screen.
        if w > h && w <= h*3/2 {
            let spacing = (unit*93+500)/1000
            if layout(w - unit*125/1000, spacing, 3, offset: 77) { return true }
        }
        // Old mobile action tray: three wider cells, aligned to the safe area.
        if w > h*3/2 {
            if layout(w*897/1000, (w*89+500)/1000, 3) { return true }
            if layout(w - unit*222/1000, (unit*193+500)/1000, 3) { return true }
            if layout(w*818/1000, (w*78+500)/1000, 3, offset: 81) { return true }
            if layout(w*913/1000, (w*72+500)/1000, 4, offset: 159) { return true }
        }
        return false
    }

    func friendHeader() -> Bool {
        let unit = min(Double(h), Double(w) * 0.78)
        let scale = unit / Double(w)
        func column(_ from: Double, _ to: Double) -> ClosedRange<Double> {
            (1 - to * scale)...(1 - from * scale)
        }
        let foot = (1 - 0.036 * unit / Double(h))...(1 - 0.014 * unit / Double(h))
        if cap(x: column(0.019, 0.049), y: foot, ratio: 1.70, wideInk: true),
           cap(x: column(0.116, 0.174), y: foot, ratio: 2.55, wideInk: true),
           cap(x: column(0.204, 0.293), y: foot, ratio: 1),
           (cap(x: column(0.015, 0.046), y: 0.016...0.105, ratio: 1) ||
            cap(x: column(0.625, 0.699), y: 0.016...0.105, ratio: 1) ||
            cap(x: column(0.340, 0.416), y: 0.016...0.105, ratio: 1)) { return true }

        return false
    }

    func friendBar() -> Bool {
        let unit = min(Double(h), Double(w) * 0.78)
        // Without keyboard hints require a continuous dimmed edge AND a
        // sequence of alternating tier strokes or a branching vertical tree.
        // The column is anchored to the right of the window. Its width varies
        // with aspect ratio and the game's own safe area.
        let first = max(w/3, w - Int(unit * 0.90)), last = w - Int(unit * 0.32)
        guard first <= last else { return false }
        let gap = max(2, Int(unit / 230))
        var edge = 0, strength = 0
        for x in first...last {
            var contrast = 0, score = 0
            for row in 0..<20 {
                let y = h * (15 + row * 4) / 100
                let delta = light(x - gap, y) - light(x + gap, y)
                if delta > 8 { contrast += 1; score += min(80, delta) }
                if contrast + (19 - row) < 13 { break }
            }
            if contrast >= 13 && score > strength { edge = x; strength = score }
        }
        guard strength > 240 else { return false }
        let width = w - edge
        // A scene cut or a wall can give a strong edge along the lower
        // half alone. The newer layered drawer also shades the top half.
        // Older trees are much more translucent, so only apply this gate
        // to the pair of shallow slopes used by the newer layout.
        var upper = 0, lower = 0
        for row in 0..<20 {
            let y = h * (15 + row*4) / 100
            // Skip the first mixed edge pixel on fractional window scales.
            let inside = light(edge+2*gap,y), outside = light(edge-gap,y)
            if inside < 110 && outside-inside > 8 && inside*2 < outside + 14 {
                if row < 10 { upper += 1 } else { lower += 1 }
            }
        }
        let layered = min(upper,lower) >= 3 && upper+lower >= 10
        // A pillar with diagonal braces can look exactly like the old tree.
        // Require filled interiors of two separate action symbols. Thin lines,
        // lone sparks and their intersections do not supply that evidence.
        func hasActions() -> Bool {
            let d = max(2, Int(unit * 0.004))
            let start = edge + width / 5, end = w - width / 12
            var firstY: Int?
            for y in stride(from: h / 8, to: h - h / 18, by: d) {
                for x in stride(from: start, to: end, by: d) {
                    guard light(x,y) > 135 else { continue }
                    var filled = 0
                    for b in [y-d, y, y+d] {
                        for a in [x-d, x, x+d] where light(a,b) >= 130 { filled += 1 }
                    }
                    guard filled >= 7 else { continue }
                    let halo = min(width/14, Int(unit * 0.036))
                    let surrounding = [light(x-halo,y), light(x+halo,y), light(x,y-halo), light(x,y+halo)]
                    let value = light(x,y)
                    guard surrounding.filter({ $0 < value-38 }).count >= 2 else { continue }
                    if let firstY {
                        if y - firstY > Int(unit * 0.115) { return true }
                    } else { firstY = y }
                }
            }
            return false
        }
        let step = max(2, Int(unit * 0.008))
        let span = step * 7
        let margin = max(3, step)
        let tolerance = max(1, Int(unit / 380))
        @inline(__always) func ridge(_ x: Int, _ y: Int) -> Bool {
            guard x >= margin, x + margin < w else { return false }
            let value = light(x,y)
            return value >= 95 && value > light(x-margin,y) + 26 && value > light(x+margin,y) + 26
        }
        func segment(_ x: Int, _ y: Int, slope: Double) -> Bool {
            var missed = 0
            for n in 1...7 {
                let cx = x + Int((slope * Double(n * step)).rounded())
                var found = false
                for offset in -tolerance...tolerance where ridge(cx + offset, y + n * step) {
                    found = true
                    break
                }
                if !found { missed += 1; if missed > 1 { return false } }
            }
            return true
        }
        var up: Int?, down: Int?, branch = false
        var trunks = [(Int,Int)]()
        var aligned = false
        for y in stride(from: h/8, to: h - span - h/18, by: max(3, 2 * step)) {
            for x in (edge + width/18)...(edge + width * 83/100) where ridge(x, y) {
                let percentage = (x - edge) * 100 / width
                if layered && percentage <= 23 {
                    // Slopes differ between the keyboard and touch layouts.
                    for slope in [0.15, 0.29] {
                        if segment(x, y, slope: slope) { down = y }
                        if segment(x, y, slope: -slope) { up = y }
                        if let up, let down, abs(up-down) > max(span,Int(unit*0.086)) { return hasActions() }
                    }
                }
                if (35...64).contains(percentage), segment(x, y, slope: 0) {
                    if let (_, cy) = trunks.first(where: { abs($0.0 - x) <= tolerance + 1 }) {
                        if y - cy > 2 * span { aligned = true }
                    } else if trunks.count < 12 { trunks.append((x, y)) }
                }
                if (12...44).contains(percentage), segment(x, y, slope: 1) { branch = true }
                if (56...83).contains(percentage), segment(x, y, slope: -1) { branch = true }
                if branch && aligned { return hasActions() }
            }
        }
        return false
    }
}
