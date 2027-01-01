// Separate offscreen renderer. Never starts the bridge or requests privacy access.
import AppKit
import SwiftUI

@main
struct PanelRenderTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.applicationIconImage = NSImage(contentsOfFile: ".build/SkyMouse.icns")
        let dir = URL(fileURLWithPath: ".build/panel-tests")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            var expected = [Int: Data]()
            var cases: [(String, SettingsPage, Int)] = [("setup", .home, 0), ("partial", .home, 3),
                                     ("home", .home, 7), ("guide", .guide, 7),
                                     ("advanced", .advanced, 7), ("diagnostics", .diagnostics, 7),
                                     ("manual", .home, 7)]
            for mask in 0..<7 {
                if ![0, 3].contains(mask) { cases.append(("missing-\(mask)", .home, mask)) }
                cases.append(("blocked-\(mask)", .diagnostics, mask))
            }
            let profiles: [String: PrivacySystem] = [
                "sonoma": PrivacySystem(major: 14, minor: 0),
                "sequoia": PrivacySystem(major: 15, minor: 0),
                "gate": PrivacySystem(major: 27, minor: 0),
                "scope": PrivacySystem(major: 27, minor: 3),
                "limited": PrivacySystem(major: 27, minor: 3),
                "input27": PrivacySystem(major: 27, minor: 3),
                "screen27": PrivacySystem(major: 27, minor: 3)
            ]
            for id in profiles.keys.sorted() {
                let mask = ["limited": 6, "input27": 1, "screen27": 3, "sequoia": 3][id] ?? 0
                cases.append((id, .diagnostics, mask))
            }
            var simulated = [String: Data]()
            for (id, page, mask) in cases {
                let bridge = Bridge()
                bridge.gain = 1.2
                bridge.invertX = true
                bridge.invertY = true
                bridge.lockExternal = id != "manual"
                bridge.zoomRoute = id == "advanced" ? .pixel : .pinch
                if id == "manual" {
                    bridge.rightClick = true
                    bridge.enabled = false
                    bridge.cursorKey = .command
                }
                let access = SetupAccess(trusted: id == "limited" || mask & 1 != 0, posting: mask & 1 != 0, input: mask & 2 != 0, screen: mask & 4 != 0)
                let root = SettingsPanel(bridge: bridge, access: access, page: page, system: profiles[id] ?? .current)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: root)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = app.appearance
                window.contentView = host
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))
                host.layoutSubtreeIfNeeded()
                let rect = host.bounds
                precondition(rect.width == 552 && rect.height > 0)
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { fatalError() }
                host.cacheDisplay(in: rect, to: bitmap)
                let png = bitmap.representation(using: .png, properties: [:])!
                if profiles[id] != nil {
                    precondition(!access.ready)
                    simulated[id] = png
                } else if !access.ready {
                    if page == .home { expected[mask] = png }
                    else {
                        precondition(expected[mask] == png, "Diagnostic screen was visible without all permissions")
                        window.close()
                        continue
                    }
                }
                let file = dir.appendingPathComponent("\(id)-\(dark ? "dark" : "light").png")
                try png.write(to: file)
                print(file.lastPathComponent, bitmap.pixelsWide, bitmap.pixelsHigh)
                window.close()
            }
            precondition(Set(simulated.values).count == profiles.count)
            print("7 组跨版本引导画面可区分，含 27.3 部分授权")
            precondition(Set(expected.values).count == 7, "Every partial state must be visually distinct")
            print("全部 7 种缺权组合从首页和诊断页进入时均显示相同的授权引导")
        }
    }
}
