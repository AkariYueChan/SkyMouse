import CoreGraphics
import CoreText
import Foundation

// 仅在内存中绘制几何图形，不需要屏幕录制权限或游戏截图。
@main
enum MenuDetectorTests {
    static func main() {
        var count = 0
        for height in [584, 506] {
            let h = CGFloat(height)
            func expect(_ cue: MenuCue, _ name: String, interaction: Bool = false,
                        paint: (CGContext) -> Void) {
                let ctx = CGContext(data: nil, width: 900, height: height, bitsPerComponent: 8,
                                    bytesPerRow: 900 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x: 0, y: h)
                ctx.scaleBy(x: 1, y: -1)
                ctx.setFillColor(red: 0.06, green: 0.14, blue: 0.19, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 900, height: h))
                paint(ctx)
                let image = ctx.makeImage()!
                let actual = MenuDetector.classify(image, interaction: interaction)
                let direct = MenuDetector.classify(DetectorFixtures.surface(image), interaction: interaction)
                let combined = MenuDetector.read(DetectorFixtures.surface(image), strict:true, checkReturn:true)!
                let monitoring = MenuDetector.classify(image,proactive:true)
                precondition(combined.cue == monitoring, "\(name) 光标模式不能改变开菜单判断")
                if name == "聊天左下角优先于光翼" || name == "互动时忽略左下角单键" {
                    precondition(combined.cue == .play && combined.returnCue == .menu)
                }
                precondition(direct == actual, "\(name)（900×\(height)）两种图像格式的结果不同")
                precondition(actual == cue, "\(name)（900×\(height)）期望 \(cue)，得到 \(actual)")
                count += 1
            }
            let wingY = (h * (height == 584 ? 0.084 : 0.046)).rounded()
            let escapeY = (h * 0.96).rounded()
            expect(.uncertain, "暗色过场") { _ in }
            expect(.uncertain, "纯色雪地") { ctx in
                ctx.setFillColor(red: 0.92, green: 0.96, blue: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 900, height: h))
            }
            expect(.play, "光翼") { wing($0, y: wingY) }
            expect(.uncertain, "大面积夕阳不是光翼") { ctx in
                ctx.setFillColor(red: 1, green: 0.80, blue: 0.25, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 900, height: h/4))
            }
            for mask in 0...3 {
                expect(mask == 3 ? .play : .uncertain, "空翼与红点组合") { ctx in
                    if mask & 1 != 0 {
                        ctx.setFillColor(gray: 1, alpha: 1)
                        ctx.fillEllipse(in: CGRect(x: 446, y: wingY-4, width: 8, height: 9))
                    }
                    if mask & 2 != 0 {
                        ctx.setFillColor(red: 0.96, green: 0.25, blue: 0.24, alpha: 1)
                        ctx.fillEllipse(in: CGRect(x: 447 + h * 0.034, y: wingY-7, width: 6, height: 6))
                    }
                }
            }
            expect(.menu, "主菜单右下角") { keycap($0, x: 863, y: escapeY) }
            expect(.menu, "星盘淡色返回键") { ctx in
                ctx.setAlpha(0.8)
                keycap(ctx, x: 863, y: escapeY)
            }
            expect(.menu, "聊天左下角优先于光翼") { ctx in
                wing(ctx, y: wingY)
                keycap(ctx, x: 19, y: (h * 0.975).rounded())
            }
            expect(.play, "中间操作提示不属于菜单") { ctx in
                wing(ctx, y: wingY)
                keycap(ctx, x: 354, y: (h * 0.64).rounded())
            }
            let cornerY = (h * 0.976).rounded(), tabY = (h * 0.52).rounded()
            for interaction in [false, true] {
                expect(.menu, "E 菜单右下角 Esc 优先于光翼", interaction: interaction) { ctx in
                    wing(ctx, y: wingY)
                    keycap(ctx, x: 882, y: cornerY)
                }
            }
            expect(.menu, "互动打开衣柜，光翼仍然可见", interaction: true) { ctx in
                wing(ctx, y: wingY)
                keycap(ctx, x: 863, y: escapeY)
            }
            expect(.play, "互动时忽略左下角单键", interaction: true) { ctx in
                wing(ctx, y: wingY)
                keycap(ctx, x: 19, y: cornerY)
            }
            expect(.uncertain, "互动时仅左下角单键", interaction: true) { ctx in
                keycap(ctx, x: 19, y: cornerY)
            }
            expect(.play, "右下角方形 F 提示", interaction: true) { ctx in
                wing(ctx, y: wingY)
                squareCap(ctx, x: 882, y: cornerY)
            }
            expect(.play, "单侧方形提示", interaction: true) { ctx in
                wing(ctx, y: wingY)
                squareCap(ctx, x: 25, y: tabY)
            }
            expect(.menu, "星盘双侧提示优先于光翼", interaction: true) { ctx in
                wing(ctx, y: wingY)
                squareCap(ctx, x: 25, y: tabY)
                squareCap(ctx, x: 875, y: tabY)
            }
        }
        print("返回提示、光翼与空画面通过 \(count) 项合成图检查")
        testAntialiasing()
        testIsolatedEdges()
    }

    private static func testIsolatedEdges() {
        var successes = 0, failures = [String]()
        for h in [416,450,506,562,584,675] {
            for bg in [0.14,0.46] {
                for opacity in [0.8,1.0] {
                    for offset in [0.0,0.25,0.5,0.75] {
                        let ctx = CGContext(data: nil,width:900,height:h,bitsPerComponent:8,bytesPerRow:3600,
                                            space:CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                        ctx.setFillColor(gray:bg,alpha:1)
                        ctx.fill(CGRect(x:0,y:0,width:900,height:h))
                        ctx.translateBy(x:860+offset,y:Double(h)*0.043+offset)
                        ctx.setAlpha(opacity)
                        keycap(ctx,x:0,y:0)
                        for connected in [false,true] {
                            if connected {
                                // Two strokes extend out of the apparent key.
                                // They are part of the same bright object.
                                ctx.setFillColor(gray:1,alpha:1)
                                ctx.fill(CGRect(x:-8,y:4,width:5,height:12))
                                ctx.fill(CGRect(x:3,y:-15,width:5,height:12))
                            }
                            let cue = MenuDetector.classify(DetectorFixtures.surface(ctx.makeImage()!),proactive:true)!
                            if (cue == .menu) == connected {
                                failures.append("\(h) \(bg) \(opacity) \(offset) 相连 \(connected) 得到 \(cue)")
                            } else { successes += 1 }
                        }
                    }
                }
            }
        }
        print("独立返回键、外接亮纹与亚像素位置通过 \(successes) 项，异常 \(failures.count)")
        if !failures.isEmpty { for line in failures.prefix(10) { print(line) }; exit(1) }
    }

    // Compare anti-aliased text with the same unmarked background at subpixel offsets.
    private static func testAntialiasing() {
        let font = CTFontCreateWithName("Helvetica" as CFString, 7, nil)
        var count = 0
        for height in [506, 584] {
            for opacity in [0.75, 0.9, 1.0] {
                let text = NSAttributedString(string: "ESC", attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.2, alpha: opacity)
                ])
                for bg in [0.1, 0.35, 0.5] {
                    for x in [860.5, 862.3, 863.2, 866.0] {
                        let ctx = CGContext(data: nil, width: 900, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 3600, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                        ctx.setFillColor(red: bg, green: bg + 0.07, blue: bg + 0.1, alpha: 1)
                        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: height))
                        let y = Double(height) * 0.04
                        let rect = CGRect(x: x-9, y: y-5.5, width: 18, height: 11)
                        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
                        ctx.setFillColor(red: 1, green: 1, blue: 0.95, alpha: opacity)
                        ctx.fillPath()
                        let blank = ctx.makeImage()!
                        precondition(MenuDetector.classify(blank) != .menu, "无字方块误判")
                        precondition(MenuDetector.classify(blank, interaction: true) != .menu, "互动无字方块误判")
                        ctx.textPosition = CGPoint(x: x-7.2, y: y-2.4)
                        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
                        let marked = ctx.makeImage()!
                        precondition(MenuDetector.classify(marked) == .menu, "抗锯齿返回键漏检")
                        precondition(MenuDetector.classify(marked, interaction: true) == .menu, "互动返回键漏检")
                        count += 1
                    }
                }
            }
        }
        print("通过 \(count) 组抗锯齿返回键与无字背景对照检查")
    }

    private static func squareCap(_ ctx: CGContext, x: CGFloat, y: CGFloat) {
        let rect = CGRect(x: x - 5, y: y - 5, width: 11, height: 11)
        ctx.setFillColor(red: 1, green: 1, blue: 0.93, alpha: 1)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
        ctx.setFillColor(gray: 0.23, alpha: 1)
        ctx.fill(CGRect(x: x - 1, y: y - 2, width: 1, height: 5))
        ctx.fill(CGRect(x: x - 1, y: y - 2, width: 3, height: 1))
        ctx.fill(CGRect(x: x - 1, y: y, width: 3, height: 1))
    }

    private static func keycap(_ ctx: CGContext, x: CGFloat, y: CGFloat) {
        let rect = CGRect(x: x - 9, y: y - 5, width: 18, height: 11)
        ctx.setFillColor(red: 1, green: 1, blue: 0.93, alpha: 1)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil))
        ctx.fillPath()
        ctx.setFillColor(gray: 0.23, alpha: 1)
        let ink = ["111 111 111", "100 100 100", "111 111 100", "100 001 100", "111 111 111"]
        for (row, line) in ink.enumerated() {
            for (column, mark) in line.enumerated() where mark == "1" {
                ctx.fill(CGRect(x: x - 5 + CGFloat(column), y: y - 2 + CGFloat(row), width: 1, height: 1))
            }
        }
    }

    private static func wing(_ ctx: CGContext, y: CGFloat) {
        let center = CGPoint(x: 450, y: y - 6)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 447, y: y - 9, width: 6, height: 6))
        ctx.setStrokeColor(red: 1, green: 0.87, blue: 0.21, alpha: 1)
        ctx.setLineWidth(7)
        for n in 0..<12 {
            let angle = CGFloat.pi * (0.1 + CGFloat(n) / 15)
            ctx.addArc(center: center, radius: 10, startAngle: angle, endAngle: angle + 0.16, clockwise: false)
            ctx.strokePath()
        }
    }
}
