import AppKit
import ApplicationServices

// Construct AX values locally. Never query a window, the display list or a PID.
@main
enum FullScreenEdgeTests {
    static func main() {
        var checks = 0
        for screen in [CGRect(x: 0, y: 0, width: 1512, height: 982),
                       CGRect(x: -1920, y: -120, width: 1920, height: 1080),
                       CGRect(x: 128, y: -900, width: 1440, height: 900),
                       CGRect(x: 1512, y: 320, width: 1024, height: 600)] {
            let guardArea = FullScreenEdge.rightGuard(in: screen)
            precondition(!guardArea.intersects(screen))
            precondition(guardArea.intersects(screen.offsetBy(dx: screen.width, dy: 0)))
            precondition(guardArea.intersects(screen.offsetBy(dx: screen.width, dy: screen.height - 40)))
            precondition(!guardArea.intersects(screen.offsetBy(dx: -screen.width, dy: 0)))
            for top: CGFloat in [0, 24, 38, 64] {
                let rect = CGRect(x: screen.minX, y: screen.minY + top,
                                  width: screen.width, height: screen.height - top)
                precondition(FullScreenEdge.geometryFits(rect: rect, screen: screen))
                let point = FullScreenEdge.point(in: rect)
                precondition(point.x == screen.maxX - 1 && point.y == point.y.rounded())
                precondition((64...104).contains(screen.maxY - point.y) && rect.contains(point))
                var origin = rect.origin, extent = rect.size
                let p = AXValueCreate(.cgPoint, &origin)!, s = AXValueCreate(.cgSize, &extent)!
                let full = NSNumber(value: true)
                let attributes = [full, p, s] as CFArray
                let good = attributes as [AnyObject]
                precondition(FullScreenEdge.matches(good, rect: rect))
                let invalid: [[AnyObject]] = [
                    [], [full, p], [NSNumber(value: false), p, s], [NSNumber(value: 1), p, s],
                    [NSNull(), p, s], [full, NSNull(), s], [full, p, NSNull()], [full, s, p]
                ]
                for values in invalid { precondition(!FullScreenEdge.matches(values, rect: rect)) }
                for other in [rect.offsetBy(dx: 1, dy: 0), rect.offsetBy(dx: 0, dy: -1),
                              rect.insetBy(dx: 0, dy: 5), rect.insetBy(dx: -40, dy: 0),
                              CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: rect.height - 1))] {
                    precondition(!FullScreenEdge.geometryFits(rect: other, screen: screen))
                    precondition(!FullScreenEdge.matches(good, rect: other))
                }
                checks += 1
            }
            let cropped = CGRect(x: screen.minX, y: screen.minY + 65,
                                 width: screen.width, height: screen.height - 65)
            for other in [cropped, .null, .zero, .infinite] {
                precondition(!FullScreenEdge.geometryFits(rect: other, screen: screen))
            }
        }
        precondition(!FullScreenEdge.geometryFits(rect: .infinite, screen: .infinite))
        print("全屏右侧落点、顶部安全区、窗口缩放、跨屏、右侧邻屏与模拟 AX 属性检查通过 \(checks) 组")
    }
}
