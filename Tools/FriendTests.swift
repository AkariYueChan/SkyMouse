import Foundation
import CoreGraphics
import CoreText
import ImageIO

@main
enum FriendTests {
    private static func canvas(_ height: Int) -> CGContext {
        CGContext(data: nil, width: 900, height: height, bitsPerComponent: 8, bytesPerRow: 3600,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    // Reconstruct just the geometry of the five keyboard hints. No actual
    // friend's name, avatar, actions or screen pixels are part of this test.
    static func main() {
        var failures = [String](), positives = 0, negatives = 0
        for (height, title) in [(584,22), (562,0), (506,0), (540,17), (675,24), (450,15)] {
            for opacity in [0.80, 1.0] {
                for offset in [0.0, 0.45] {
                    for mask in 0..<32 {
                        let ctx = canvas(height)
                        let ratio = Double(height-title) / 1454
                        ctx.setFillColor(gray: 0.24, alpha: 1)
                        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: height))
                        ctx.translateBy(x: 900 + offset, y: offset)
                        ctx.scaleBy(x: ratio, y: ratio)
                        // Deliberately keep the wing visible behind the panel.
                        ctx.setFillColor(red: 1, green: 0.79, blue: 0.07, alpha: 1)
                        ctx.fill(CGRect(x: -460/ratio, y: Double(height-44)/ratio, width: 20/ratio, height: 7/ratio))
                        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
                        for (i, item) in [("Z",562.0,1410.0,28.0), ("C",43,1410,28), ("Q",341,36,28),
                                          ("SPACE",199,36,71), ("ESC",48,36,47)].enumerated() {
                            guard mask & (1 << i) != 0 else { continue }
                            let (text, x, y, width) = item
                            let box = CGRect(x: -x - width/2, y: y-14, width: width, height: 28)
                            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
                            ctx.setFillColor(red: 1, green: 0.99, blue: 0.94, alpha: opacity)
                            ctx.fillPath()
                            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                                NSAttributedString.Key(kCTFontAttributeName as String): font,
                                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.13, alpha: 1)
                            ]))
                            ctx.textPosition = CGPoint(x: box.midX - CTLineGetTypographicBounds(line, nil, nil, nil)/2,
                                                       y: box.midY - 6)
                            CTLineDraw(line, ctx)
                        }
                        let expected = mask & 28 == 28 && mask & 3 != 0
                        if expected { positives += 1 } else { negatives += 1 }
                        let image = ctx.makeImage()!
                        let old = MenuDetector.classify(image, interaction: true)
                        let reading = MenuDetector.read(DetectorFixtures.surface(image), strict: true)!
                        if old != reading.cue || (reading.cue == .friends) != expected || reading.friendKeys != expected {
                            failures.append("高度 \(height) 标题 \(title) 明度 \(opacity) 偏移 \(offset) 键组 \(mask) \(old)")
                        }
                    }
                }
            }
        }
        var legacyChecks = 0
        for height in [414, 450, 506, 584, 675] {
            for shift in [-0.07, 0.0, 0.082] {
                for brightness in [0.67, 1.0] {
                    for pattern in 0..<16 {
                        let ctx = canvas(height)
                        ctx.translateBy(x: 0, y: Double(height))
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.setFillColor(gray: 0.51, alpha: 1)
                        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: height))
                        let panel = pattern & 1 != 0, spine = pattern & 2 != 0, branches = pattern >> 2
                        DetectorFixtures.legacy(ctx, height: Double(height), panel: panel, spine: spine,
                                                branches: branches, shift: shift, brightness: brightness)
                        let reading = MenuDetector.read(DetectorFixtures.surface(ctx.makeImage()!), strict: true)!
                        let cue = reading.cue
                        if reading.friendKeys || (cue == .friends) != (panel && spine && branches != 0) {
                            failures.append("旧版 \(height) 位置 \(shift) 亮度 \(brightness) 图形 \(pattern) 得到 \(String(describing: cue))")
                        }
                        legacyChecks += 1
                    }
                }
            }
        }
        print("旧版面板、滚动、锁定节点、单侧分支及暗色背景对照 \(legacyChecks) 项")
        // Optional offline public references, excluded from the application.
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Input/Reference")
        var checked = 0
        for name in ["TGC.png", "FriendEmote.jpg", "FriendOld.jpeg", "PC.png"] {
            let url = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            let height = Int((Double(image.height) * 900 / Double(image.width)).rounded())
            for title in [0, 22] {
                let ctx = canvas(height + title)
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 900, height: height))
                let fixture = ctx.makeImage()!
                let actual = MenuDetector.classify(DetectorFixtures.surface(fixture), proactive: true)
                checked += 1
                if actual != .friends { failures.append("公开图 \(name) 标题 \(title) 得到 \(String(describing: actual))") }
            }
        }
        print("好友栏检测，键位完整 \(positives)，提示缺失 \(negatives)，参考图 \(checked)，异常 \(failures.count)")
        if !failures.isEmpty {
            for issue in failures.prefix(12) + failures.suffix(8) { print(issue) }
            exit(1)
        }
    }
}
