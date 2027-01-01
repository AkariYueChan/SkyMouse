import CoreGraphics
import CoreVideo
import Foundation

// Synthetic images only. The row alignment intentionally leaves padding after
// each 900-pixel scanline, as a ScreenCaptureKit buffer frequently does.
enum DetectorFixtures {
    // Older friendship controls use thin vertical connectors and diagonal
    // branches. Draw no game assets or text. A single arm may remain after
    // scrolling. A bare column without branches should not be sufficient.
    static func legacy(_ ctx: CGContext, height: Double, panel: Bool, spine: Bool, branches: Int,
                       shift: Double, brightness: Double) {
        let width = height * 0.60, edge = 900 - width
        if panel {
            ctx.setFillColor(gray: 0.135, alpha: 1)
            ctx.fill(CGRect(x: edge, y: 0, width: width, height: height))
        }
        let x = edge + width * 0.5
        ctx.setLineWidth(height * 0.003)
        ctx.setStrokeColor(gray: brightness, alpha: 1)
        if spine {
            for yy in [0.10, 0.39, 0.67] {
                ctx.move(to: CGPoint(x: x, y: (yy + shift)*height))
                ctx.addLine(to: CGPoint(x: x, y: (yy + shift + 0.15)*height))
                ctx.strokePath()
                let radius = height * 0.015
                ctx.setFillColor(gray: brightness, alpha: 1)
                ctx.fillEllipse(in: CGRect(x: x-radius, y: height*(yy+shift+0.2)-radius,
                                           width: 2*radius, height: 2*radius))
            }
        }
        for sign in [-1.0, 1.0] {
            guard branches & (sign < 0 ? 1 : 2) != 0 else { continue }
            ctx.move(to: CGPoint(x: x + sign*height*0.155, y: height*(0.447+shift)))
            ctx.addLine(to: CGPoint(x: x + sign*height*0.047, y: height*(0.555+shift)))
            ctx.strokePath()
        }
    }

    static func surface(_ image: CGImage) -> CVPixelBuffer {
        let width = image.width, height = image.height
        var result: CVPixelBuffer?
        let options = [kCVPixelBufferBytesPerRowAlignmentKey: 256] as CFDictionary
        precondition(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, options, &result) == kCVReturnSuccess)
        let buffer = result!
        precondition(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        if width == 900 { precondition(stride > 4 * width) }
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    static func measure(_ image: CGImage, _ label: String) {
        let buffer = surface(image)
        let expected = MenuDetector.classify(image, proactive: true)
        var converted: [UInt64] = [], direct: [UInt64] = []
        func sample(_ read: () -> MenuCue?) -> UInt64 {
            let begin = DispatchTime.now().uptimeNanoseconds
            let cue = read()
            let end = DispatchTime.now().uptimeNanoseconds
            precondition(cue == expected)
            return end - begin
        }
        for i in -12..<200 {
            // Alternate order to minimise cache and warmup effects.
            for native in [i % 2 == 0, i % 2 != 0] {
                let elapsed = native ? sample { MenuDetector.classify(buffer, proactive: true) }
                                     : sample { MenuDetector.classify(image, proactive: true) }
                if i < 0 { continue }
                if native { direct.append(elapsed) } else { converted.append(elapsed) }
            }
        }
        func median(_ values: [UInt64]) -> String {
            let sorted = values.sorted()
            return String(format: "%.1f", Double(sorted[99] + sorted[100]) / 2000)
        }
        print("\(label)各 200 次本机内存识别中位数，图像转换 \(median(converted)) µs，直接读取 \(median(direct)) µs")
    }
}
