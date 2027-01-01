import CoreGraphics

// Generated geometry only. No screen capture, real game images or disk output.
@main
enum DialogTests {
    private enum Mark { case cross, check, blank }

    static func main() {
        var count = 0
        var failures: [String] = []
        func test(_ name: String, _ expected: Bool, width: Int = 900, height: Int = 584,
                  title: CGFloat = 22, shift: CGFloat = 0, spacing: CGFloat = 1,
                  opacity: CGFloat = 1, panel: Bool = true,
                  left: Mark = .cross, right: Mark = .check) {
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let w = CGFloat(width), h = CGFloat(height)
            ctx.translateBy(x: 0, y: h)
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(red: 0.70, green: 0.81, blue: 0.89, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(gray: 0.16, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: title))
            if name == "旧好友树叠加确认" {
                DetectorFixtures.legacy(ctx, height: h, panel: true, spine: true,
                                        branches: 3, shift: 0, brightness: 1)
            }

            // Map the 2328 × 1454 game area independently from the title bar.
            // A longer prompt expands vertically around the same panel centre.
            let scale = (h - title) / 1454
            ctx.translateBy(x: w / 2, y: title)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -1164, y: -56)
            if panel {
                let box = CGRect(x: 666, y: 539 - shift, width: 996, height: 489 + 2 * shift)
                ctx.setFillColor(red: 0.15, green: 0.16, blue: 0.19, alpha: 1)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: 55, cornerHeight: 55, transform: nil))
                ctx.fillPath()
            }
            for (x, mark) in [(CGFloat(997), left), (CGFloat(1332), right)] {
                ctx.saveGState()
                ctx.translateBy(x: 1164 + (x - 1164) * spacing, y: 910 + shift)
                if panel {
                    ctx.setFillColor(gray: 0.074, alpha: 1)
                    let button = CGRect(x: -55, y: -55, width: 110, height: 110)
                    ctx.addPath(CGPath(roundedRect: button, cornerWidth: 28, cornerHeight: 28, transform: nil))
                    ctx.fillPath()
                }
                draw(mark, on: ctx, opacity: opacity)
                ctx.restoreGState()
            }
            let image = ctx.makeImage()!
            let buffer = DetectorFixtures.surface(image)
            if name == "有标题栏" || name == "空白场景" { DetectorFixtures.measure(image, name) }
            let actual = DialogDetector.matches(image)
            if actual != expected { failures.append("\(name) \(width)×\(height) 期望 \(expected)，得到 \(actual)") }
            for interactive in [false, true] {
                let cue = MenuDetector.classify(image, interaction: interactive, proactive: !interactive)
                let direct = MenuDetector.classify(buffer, interaction: interactive, proactive: !interactive)
                if direct != cue { failures.append("\(name) 两种图像格式的结果不一致") }
                if (cue == .dialog) != expected { failures.append("\(name) 普通识别与主动检查结果不一致") }
            }
            count += 1
        }

        test("有标题栏", true)
        test("旧好友树叠加确认", true)
        test("无标题栏", true, height: 562, title: 0)
        test("16:9 全屏", true, height: 506, title: 0)
        test("16:9 较大画面", true, width: 1280, height: 720, title: 0, spacing: 1.03)
        test("4:3 窗口", true, height: 675, spacing: 0.97)
        test("暗色按钮图案", true, opacity: 0.78)
        test("多行提示", true, shift: 68)
        test("全屏多行提示", true, height: 506, title: 0, shift: 54, opacity: 0.87)
        test("原始窗口比例", true, width: 2328, height: 1510, title: 56)
        test("窄屏像素舍入", true, width: 900, height: 601, title: 26, shift: 23)
        test("宽屏像素舍入", true, width: 900, height: 437, title: 21)

        test("仅取消", false, right: .blank)
        test("仅确认", false, left: .blank)
        test("空按钮", false, left: .blank, right: .blank)
        test("两个叉号", false, right: .cross)
        test("两个对号", false, left: .check)
        test("左右颠倒", false, left: .check, right: .cross)
        test("无面板的浅色场景", false, panel: false)
        test("空白场景", false, panel: false, left: .blank, right: .blank)
        test("间距过宽", false, spacing: 1.9)
        test("间距过窄", false, spacing: 0.48)
        precondition(failures.isEmpty, failures.joined(separator: "\n"))
        print("确认弹窗缩放、标题栏、多行布局和干扰图形通过 \(count) 项合成图检查")
    }

    private static func draw(_ mark: Mark, on ctx: CGContext, opacity: CGFloat) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch mark {
        case .cross:
            ctx.setStrokeColor(red: 196/255, green: 190/255, blue: 168/255, alpha: opacity)
            ctx.setLineWidth(8)
            ctx.move(to: CGPoint(x: -23, y: -23))
            ctx.addLine(to: CGPoint(x: 22, y: 23))
            ctx.move(to: CGPoint(x: -23, y: 23))
            ctx.addLine(to: CGPoint(x: 22, y: -23))
        case .check:
            ctx.setStrokeColor(red: 1, green: 245/255, blue: 222/255, alpha: opacity)
            ctx.setLineWidth(10)
            ctx.move(to: CGPoint(x: -26, y: -1))
            ctx.addLine(to: CGPoint(x: -5, y: 25))
            ctx.addLine(to: CGPoint(x: 29, y: -25))
        case .blank:
            return
        }
        ctx.strokePath()
    }
}
