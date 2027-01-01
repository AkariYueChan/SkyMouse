import CoreGraphics
import CoreText
import Foundation

// Synthetic key caps only. No screenshot, text entry or screen access.
@main
enum ChatTests {
    static func main() {
        var positives = 0, negatives = 0
        var misses: [String] = []
        for (height, title) in [(584, 22), (562, 0), (506, 0), (528, 22), (675, 18), (438, 15)] {
            for alpha in [0.78, 1.0] {
                for offset in [0.0, 0.25, 0.5, 0.75] {
                    for pattern in 0...7 {
                        let ctx = CGContext(data: nil, width: 900, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 900*4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                        ctx.setFillColor(red: 0.20, green: 0.16, blue: 0.16, alpha: 1)
                        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: height))
                        // Active wing is always visible in the seated-chat scene.
                        ctx.setFillColor(red: 1, green: 0.79, blue: 0.07, alpha: 1)
                        ctx.fill(CGRect(x: 440, y: height - 44, width: 20, height: 7))
                        let scale = Double(height - title) / 1454
                        ctx.translateBy(x: offset, y: offset)
                        ctx.scaleBy(x: scale, y: scale)
                        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
                        for (i, item) in [("ESC", 25.0, 47.0), ("ENTER", 165.0, 72.0), ("T", 329.0, 28.0)].enumerated() {
                            guard pattern & (1 << i) != 0 else { continue }
                            let (str, x, width) = item
                            let rect = CGRect(x: x, y: 23, width: width, height: 28)
                            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
                            ctx.setFillColor(red: 1, green: 0.99, blue: 0.94, alpha: alpha)
                            ctx.fillPath()
                            let text = NSAttributedString(string: str, attributes: [
                                NSAttributedString.Key(kCTFontAttributeName as String): font,
                                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.13, alpha: 1)
                            ])
                            let line = CTLineCreateWithAttributedString(text)
                            ctx.textPosition = CGPoint(x: rect.midX - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: 30)
                            CTLineDraw(line, ctx)
                        }
                        let image = ctx.makeImage()!
                        let expected: MenuCue = pattern == 7 ? .chat : .play
                        if pattern == 7 { positives += 1 } else { negatives += 1 }
                        let actual = MenuDetector.classify(image, interaction: true)
                        let direct = MenuDetector.classify(DetectorFixtures.surface(image), interaction: true)
                        if direct != actual { misses.append("BGRA 不匹配 \(height) / \(pattern)") }
                        if actual != expected {
                            misses.append("height \(height) title \(title) alpha \(alpha) offset \(offset) pattern \(pattern) → \(actual)")
                        }
                        let proactive = MenuDetector.classify(image, proactive: true)
                        precondition(actual == proactive)
                        if pattern == 7 && MenuDetector.classify(image) != .chat {
                            misses.append("普通菜单检测未识别聊天栏 \(height) / \(offset)")
                        }
                    }
                }
            }
        }
        if !misses.isEmpty {
            print("未通过 \(misses.count) / \(positives + negatives)")
            for name in misses.prefix(25) { print(name) }
            exit(1)
        }
        print("坐下聊天与光翼同屏通过 \(positives) 项，缺键及场景干扰通过 \(negatives) 项")
    }
}
