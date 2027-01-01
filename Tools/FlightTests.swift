import CoreGraphics
import CoreText
import Foundation

// Recreate only relative dimensions of the corner hints in memory. No client
// screenshots or game files. Draw in bottom-left coordinates.
@main
enum FlightTests {
    static func key(_ ctx: CGContext, _ label: String, x: CGFloat, y: CGFloat) {
        let key = CGRect(x: x-23.5, y: y-14, width: 47, height: 28)
        ctx.addPath(CGPath(roundedRect: key, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(red: 1, green: 1, blue: 0.94, alpha: 1)
        ctx.fillPath()
        let text = NSAttributedString(string: label, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 18, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.14, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(text)
        ctx.textPosition = CGPoint(x: x-CTLineGetTypographicBounds(line, nil, nil, nil)/2, y: y-6.5)
        CTLineDraw(line, ctx)
    }

    enum Overlay { case none, escape, wardrobe, chat, dialog }
    static func sample(width: Int, height: Int, title: Int, background: CGFloat,
                       offset: CGFloat, wing: Bool, mode: Int, alpha: CGFloat, overlay: Overlay) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let w = CGFloat(width), h = CGFloat(height-title)
        ctx.setFillColor(gray: background, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if wing {
            ctx.setFillColor(red: 1, green: 0.85, blue: 0.2, alpha: 1)
            ctx.fill(CGRect(x: w/2 - h*0.017, y: h*0.943, width: h*0.034, height: h*0.014))
        }
        ctx.translateBy(x: w + offset, y: offset/2)
        let scale = h/1454
        ctx.scaleBy(x: scale, y: scale)
        if mode >= 0 {
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.translateBy(x: -88, y: 88)
            ctx.setFillColor(gray: 0.05, alpha: 0.55)
            ctx.fillEllipse(in: CGRect(x: -48, y: -48, width: 96, height: 96))
            ctx.setStrokeColor(gray: 0.85, alpha: 0.7)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: -44, y: -44, width: 88, height: 88))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: -8, y: 9, width: 16, height: 16))
            if mode == 0 {
                ctx.move(to: CGPoint(x: -7, y: 8))
                ctx.addLine(to: CGPoint(x: 7, y: 8))
                ctx.addLine(to: CGPoint(x: 22, y: -12))
                ctx.addLine(to: CGPoint(x: 0, y: -17))
                ctx.addLine(to: CGPoint(x: -22, y: -12))
                ctx.fillPath()
            } else {
                ctx.fill(CGRect(x: -32, y: -2, width: 64, height: 10))
                ctx.fill(CGRect(x: -6, y: -18, width: 12, height: 23))
            }
            key(ctx, "TAB", x: 35, y: -36)
            ctx.restoreGState()
        }
        switch overlay {
        case .none: break
        case .escape: key(ctx, "ESC", x: -96, y: 60)
        case .wardrobe: key(ctx, "ESC", x: -48, y: 36)
        case .chat:
            ctx.translateBy(x: -w/scale, y: 0)
            key(ctx, "ESC", x: 49, y: 37)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 165, y: 23, width: 72, height: 28))
            ctx.fill(CGRect(x: 329, y: 23, width: 28, height: 28))
            ctx.setFillColor(gray: 0.15, alpha: 1)
            for x in stride(from: 176, through: 224, by: 8) {
                ctx.fill(CGRect(x: x, y: 30, width: 3, height: 14))
            }
            ctx.fill(CGRect(x: 341, y: 30, width: 4, height: 14))
        case .dialog:
            ctx.translateBy(x: -w/scale/2, y: 0)
            ctx.setFillColor(gray: 0.14, alpha: 1)
            ctx.fill(CGRect(x: -498, y: 482, width: 996, height: 489))
            ctx.setStrokeColor(gray: 1, alpha: 1)
            ctx.setLineWidth(9)
            ctx.setLineCap(.round)
            for (dx,dy) in [(1.0,1.0),(1.0,-1.0)] {
                ctx.move(to: CGPoint(x: -167 - dx*21, y: 600 - dy*21))
                ctx.addLine(to: CGPoint(x: -167 + dx*21, y: 600 + dy*21))
                ctx.strokePath()
            }
            ctx.move(to: CGPoint(x: 144, y: 600))
            ctx.addLine(to: CGPoint(x: 161, y: 583))
            ctx.addLine(to: CGPoint(x: 192, y: 617))
            ctx.strokePath()
        }
        return ctx.makeImage()!
    }

    static func main() {
        var cases = 0, errors = [String](), menuErrors = 0, transitions = 0, positives = 0
        for (w,h,title) in [(900,584,22),(900,562,0),(900,506,0),(900,437,21),
                            (900,675,24),(1280,720,0),(720,467,18)] {
            for bg in [0.10,0.42,0.74,0.96] as [CGFloat] {
                for mode in [0,1] {
                    for wing in [true,false] {
                        for opacity in [0.68,0.84,1.0] as [CGFloat] {
                            for phase in [0.0,0.33,0.67] as [CGFloat] {
                                let img = sample(width:w,height:h,title:title,background:bg,
                                                 offset:phase,wing:wing,mode:mode,alpha:opacity,overlay:.none)
                                let buf = DetectorFixtures.surface(img)
                                for strict in [true,false] {
                                    let cue = MenuDetector.read(buf,strict:strict)!.cue
                                    cases += 1
                                    if cue != (wing ? .play : .uncertain) {
                                        errors.append("\(w)x\(h) bg=\(bg) wing=\(wing) mode=\(mode) α=\(opacity) x=\(phase) \(cue)")
                                        if cue == .menu { menuErrors += 1 }
                                    }
                                    if phase == 0 && opacity == 1 {
                                        let copy = MenuDetector.classify(img, interaction:strict)
                                        precondition(copy == cue)
                                    }
                                    if strict && wing {
                                        var panels = LivePanels()
                                        for frame in 0..<10 {
                                            let t = Double(frame)/60
                                            if panels.observe(cue,at:t,now:t+0.002) != .none { transitions += 1 }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let flightCount = errors.count
        for (h,title) in [(584,22),(562,0),(506,0)] {
            for (overlay,expected) in [(Overlay.escape,MenuCue.menu),(.wardrobe,.menu),(.chat,.chat),(.dialog,.dialog)] {
                for mode in (expected == .menu ? [-1] : [-1,0,1]) {
                    let img = sample(width:900,height:h,title:title,background:0.19,offset:0,wing:true,
                                     mode:mode,alpha:1,overlay:overlay)
                    let cue = MenuDetector.classify(DetectorFixtures.surface(img), proactive:true)!
                    if cue != expected { errors.append("对照 \(h) \(overlay) mode=\(mode) \(cue)") }
                    positives += 1
                }
            }
        }
        print("两种飞行提示、明暗、光翼、窗口比例与两种识别路径 \(cases) 项，异常 \(flightCount)，识别为菜单 \(menuErrors)，连续帧误开 \(transitions)")
        print("Esc、聊天、弹窗对照 \(positives) 项，异常 \(errors.count-flightCount)")
        for message in errors.prefix(4) + errors.dropFirst(flightCount).prefix(12) { print(message) }
        if !errors.isEmpty || transitions != 0 { exit(1) }
    }
}
