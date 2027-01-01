import Foundation
import CoreGraphics
import ImageIO

// Read offline public gameplay stills, vary scale and framing in memory, and
// check them with exactly the same input format as live frames. No user screen.
@main
enum SceneryTests {
    static func main() {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Input/Reference")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("Scene") && ["jpg", "png"].contains(String($0.suffix(3))) }.sorted()
        var total = 0, falseOpens = 0, labels: [String:Int] = [:]
        func evaluate(_ image: CGImage, label: String) {
            total += 1
            let cue = MenuDetector.classify(DetectorFixtures.surface(image), proactive: true)!
            labels[String(describing: cue), default: 0] += 1
            if cue != .uncertain && cue != .play {
                if falseOpens < 20 { print("异常 \(label) → \(cue)") }
                falseOpens += 1
            }
        }
        func canvas(_ h: Int) -> CGContext {
            CGContext(data: nil, width: 900, height: h, bitsPerComponent: 8, bytesPerRow: 3600,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        for file in files {
            let url = folder.appendingPathComponent(file)
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            for h in [414, 506, 584] {
                let ctx = canvas(h)
                for factor in [1.0, 1.3, 1.8, 2.5] {
                    let scale = max(900 / Double(image.width), Double(h)/Double(image.height)) * factor
                    let w = Double(image.width) * scale, height = Double(image.height) * scale
                    for x in 0...4 {
                        for y in 0...2 {
                            ctx.draw(image, in: CGRect(x: (900-w)*Double(x)/4, y: (Double(h)-height)*Double(y)/2,
                                                       width: w, height: height))
                            evaluate(ctx.makeImage()!, label: "\(file) \(h) \(factor) \(x) \(y)")
                        }
                    }
                }
                // Tilt and brighten/dim the whole scene. Fill the viewport
                // throughout the transform so black triangles at the corners
                // cannot accidentally turn this into a letterbox test.
                for angle in [-34, -18, -8, -3, 3, 8, 18, 34] {
                    let rotation = CGFloat(angle) * .pi / 180
                    let height = CGFloat(h)
                    let scale = max((900*cos(rotation)+height*abs(sin(rotation)))/CGFloat(image.width),
                                    (height*cos(rotation)+900*abs(sin(rotation)))/CGFloat(image.height)) * 1.04
                    let width = scale*CGFloat(image.width), frameHeight = scale*CGFloat(image.height)
                    for alpha in [-0.45,-0.22,0,0.14,0.35] {
                        ctx.saveGState()
                        ctx.translateBy(x: 450,y: height/2)
                        ctx.rotate(by: rotation)
                        ctx.draw(image,in: CGRect(x: -width/2,y: -frameHeight/2,width: width,height: frameHeight))
                        ctx.restoreGState()
                        ctx.setFillColor(gray: alpha > 0 ? 1 : 0,alpha: abs(alpha))
                        ctx.fill(CGRect(x:0,y:0,width:900,height:height))
                        evaluate(ctx.makeImage()!,label:"\(file) \(h) 旋转 \(angle) 明暗 \(alpha)")
                    }
                }
            }
        }
        // High-contrast architecture. Two diagonals, a single bright pole,
        // and lit points can all occur beside the same dark vertical edge.
        for angle in -12...12 {
            for x in stride(from: 540, through: 780, by: 12) {
                let ctx = canvas(584)
                ctx.setFillColor(gray: 0.68, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 584))
                ctx.translateBy(x: CGFloat(x), y: 292)
                ctx.rotate(by: Double(angle) * .pi / 180)
                ctx.setFillColor(gray: 0.11, alpha: 1)
                ctx.fill(CGRect(x: 0, y: -500, width: 500, height: 1000))
                ctx.setStrokeColor(gray: 0.9, alpha: 1)
                ctx.setLineWidth(1.7)
                for (a, b, c, d) in [(150,-400,150,400), (30,-180,145,-65),
                                      (160,65,255,-30), (34,5,48,100), (48,100,34,195)] {
                    ctx.move(to: CGPoint(x: a, y: b))
                    ctx.addLine(to: CGPoint(x: c, y: d))
                    ctx.strokePath()
                }
                evaluate(ctx.makeImage()!, label: "建筑 \(angle) \(x)")
            }
        }
        print("普通场景 \(files.count) 份，构图与明暗干扰 \(total) 项，误开 \(falseOpens)，\(labels)")
        if falseOpens != 0 { exit(1) }
    }
}
