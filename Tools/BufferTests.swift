import CoreVideo
import Foundation

// No window capture. Compare tight and padded rows of the same synthetic
// surface. A different cue when padding changes signals a stray pixel read.
@main
enum BufferTests {
    static func main() {
        typealias Result = [MenuCue?]
        func cues(width w: Int, height h: Int, pad: Int, pattern: Int,
                  format: OSType = kCVPixelFormatType_32BGRA) -> Result {
            let row = w * 4 + pad
            let memory = UnsafeMutableRawPointer.allocate(byteCount: h * row, alignment: 64)
            defer { memory.deallocate() }
            var state = UInt64(w * h + pattern + 1)
            for y in 0..<h {
                let dst = memory.advanced(by: y * row)
                if pattern == 0 || (pattern == 2 && (y < h / 10 || y >= h - h / 10)) {
                    memset(dst, 0, w * 4)
                } else {
                    let px = dst.assumingMemoryBound(to: UInt32.self)
                    for x in 0..<w {
                        state = state &* 6364136223846793005 &+ 1
                        let colour = UInt32(truncatingIfNeeded: state >> 24) & 0xffffff
                        px[x] = 0xff000000 | (pattern == 2 && x > w * 65 / 100 ? (colour & 0x5f5f5f) : colour)
                    }
                }
                memset(dst.advanced(by: w * 4), 255, pad)
            }
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreateWithBytes(nil, w, h, format, memory, row, nil, nil, nil, &buffer)
            precondition(status == kCVReturnSuccess)
            let result = [MenuDetector.classify(buffer!), MenuDetector.classify(buffer!, interaction: true),
                          MenuDetector.classify(buffer!, proactive: true)]
            precondition(result[1] == result[2])
            return result
        }

        let rejected = [MenuCue?](repeating: nil, count: 3)
        for (w,h) in [(319, 180), (900,179), (4097,330), (900,4097)] {
            precondition(cues(width: w, height: h, pad: 0, pattern: 0) == rejected)
        }
        precondition(cues(width: 900, height: 583, pad: 16, pattern: 1, format: kCVPixelFormatType_32ARGB) == rejected)
        var cases = 0
        func check(_ w: Int, _ h: Int, _ pattern: Int) {
            let ref = cues(width: w, height: h, pad: 0, pattern: pattern)
            let padded = cues(width: w, height: h, pad: 128 - (w * 4) % 128, pattern: pattern)
            precondition(ref == padded && !ref.contains(nil), "row strides \(w) × \(h) pattern \(pattern)")
            if pattern == 0 { precondition(ref.allSatisfy { $0 == .uncertain }) }
            cases += 1
        }
        let heights = [180,181,244,245,249,250,259,260,279,280,299,300,336,337,379,399,400,449,450,451,
                       473,474,505,506,507,562,563,583,584,599,600,601,674,675,702,703,899,900,901,1080]
        for h in heights {
            for pattern in 0...2 { check(900, h, pattern) }
        }
        for (w,h) in [(320,180),(321,181),(320,4096),(4096,180),(4095,4095),(4096,4096),(640,480),
                      (1281,721),(1001,501),(380,240),(512,512),(601,400),(761,400),(801,400),(2049,853)] {
            for pattern in 0...2 { check(w, h, pattern) }
        }
        print("边界尺寸、黑边与不同行距通过 \(cases) 组，另拒绝 4 组越界尺寸与 1 组非 BGRA 输入")
    }
}
