import AppKit
import CoreGraphics

private func renderIcon(pixels: Int) throws -> Data {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: pixels, height: pixels,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let sky = CGGradient(colorSpace: space, colorComponents: [
              0.15, 0.32, 0.54, 1,
              0.07, 0.17, 0.33, 1,
              0.03, 0.08, 0.19, 1
          ], locations: [0, 0.52, 1], count: 3) else {
        throw CocoaError(.fileWriteUnknown)
    }

    // Draw every size directly from the same 1024-point, bottom-left canvas.
    let scale = CGFloat(pixels) / 1024
    let small = pixels <= 32
    context.scaleBy(x: scale, y: scale)
    context.setShouldAntialias(true)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 190, cornerHeight: 190, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 22 * scale,
                      color: CGColor(gray: 0, alpha: 0.30))
    context.addPath(tile)
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(tile)
    context.clip()
    context.drawLinearGradient(sky, start: CGPoint(x: 255, y: 924),
                              end: CGPoint(x: 770, y: 100),
                              options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.addPath(tile)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.16))
    context.setLineWidth(8)
    context.strokePath()
    context.restoreGState()

    // Heavier strokes keep the mouse and wheel legible at menu and Finder sizes.
    context.setStrokeColor(CGColor(gray: 1, alpha: 1))
    context.setLineWidth(small ? 74 : 52)
    context.addPath(CGPath(roundedRect: CGRect(x: 291, y: 246, width: 338, height: 516),
                           cornerWidth: 169, cornerHeight: 169, transform: nil))
    context.strokePath()
    context.setLineCap(.round)
    context.setLineWidth(small ? 65 : 46)
    context.move(to: CGPoint(x: 460, y: 645))
    context.addLine(to: CGPoint(x: 460, y: 570))
    context.strokePath()

    context.translateBy(x: 737, y: 724)
    context.scaleBy(x: 95, y: 110)
    let waist: CGFloat = small ? 0.36 : 0.23
    context.move(to: CGPoint(x: 0, y: 1))
    for _ in 0..<4 {
        context.addCurve(to: CGPoint(x: 1, y: 0),
                         control1: CGPoint(x: waist, y: waist),
                         control2: CGPoint(x: waist, y: waist))
        context.rotate(by: -.pi / 2)
    }
    context.closePath()
    context.setFillColor(CGColor(srgbRed: 1, green: 0.87, blue: 0.58, alpha: 1))
    context.fillPath()

    guard let image = context.makeImage(),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    return data
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: MakeIcon <output.iconset>\n".utf8))
    exit(64)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 2 ? "@2x" : ""
        let name = "icon_\(points)x\(points)\(suffix).png"
        try renderIcon(pixels: points * factor).write(to: directory.appendingPathComponent(name))
    }
}
