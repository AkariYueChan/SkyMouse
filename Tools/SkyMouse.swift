import SwiftUI
import AppKit

private struct Preferences: Codable {
    var gain: Double
    var invertX: Bool
    var invertY: Bool
    var immediate: Bool?
    var response: CameraResponse?
    var wheelPixels: Int?
    var lockExternal: Bool?
    var returnMode: ReturnMode?
    var rightClick: Bool?
    var cursorKey: CursorKey?
    var reverseWheel: Bool?
    var zoomRoute: String?
    var reduceLoad: Bool?
    static var url: URL? {
        var folder = Bundle.main.bundleURL.deletingLastPathComponent()
        if folder.lastPathComponent == "Output" {
            folder = folder.deletingLastPathComponent().appendingPathComponent("Tools")
        } else if folder.lastPathComponent == ".build" {
            folder = folder.deletingLastPathComponent()
        } else { return nil }
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("SkyMouse.swift").path) else { return nil }
        return folder.appendingPathComponent("preferences.json")
    }
    private static let storageKey = "SkyMouse.Settings"
    static func load(_ bridge: Bridge) {
        bridge.invertX = true
        bridge.invertY = true
        bridge.lockExternal = true
        bridge.zoomRoute = .pinch
        let stored = url.map { try? Data(contentsOf: $0) } ?? UserDefaults.standard.data(forKey: storageKey)
        guard let data = stored,
              let p = try? JSONDecoder().decode(Self.self, from: data) else { return }
        bridge.gain = min(4, max(0.1, p.gain))
        bridge.invertX = p.invertX
        bridge.invertY = p.invertY
        bridge.response = p.response ?? (p.immediate == false ? .standard : .synced)
        bridge.wheelPixels = PixelWheel.strength(p.wheelPixels ?? PixelWheel.standard)
        bridge.lockExternal = p.lockExternal ?? false
        bridge.returnMode = p.returnMode ?? .visual
        bridge.rightClick = p.rightClick ?? false
        bridge.cursorKey = p.cursorKey ?? .option
        bridge.reverseWheel = p.reverseWheel ?? false
        bridge.zoomRoute = ZoomRoute.saved(p.zoomRoute)
        bridge.reduceLoad = p.reduceLoad ?? true
    }
    static func save(_ bridge: Bridge) {
        let p = Self(gain: bridge.gain, invertX: bridge.invertX, invertY: bridge.invertY,
                     immediate: bridge.response != .standard, response: bridge.response,
                     wheelPixels: bridge.wheelPixels,
                     lockExternal: bridge.lockExternal, returnMode: bridge.returnMode,
                     rightClick: bridge.rightClick, cursorKey: bridge.cursorKey, reverseWheel: bridge.reverseWheel,
                     zoomRoute: bridge.zoomRoute.rawValue, reduceLoad: bridge.reduceLoad)
        guard let data = try? JSONEncoder().encode(p) else { return }
        if let url {
            try? data.write(to: url, options: .atomic)
        } else {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

@MainActor
private class Delegate: NSObject, NSApplicationDelegate {
    let bridge = Bridge()
    var window: SettingsWindow!
    var item: NSStatusItem!
    var toggle: NSMenuItem!
    var status: NSMenuItem!
    private var launches = LaunchPolicy()
    private var shownAt: TimeInterval = 0
    private var applicationWatch: NSKeyValueObservation?
    private var conflict = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Old builds have no file lock. Detect them even if they launch as
        // menu-bar agents and never become the active application.
        applicationWatch = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.checkPeer() }
        }
        checkPeer()
        guard !conflict else { return }
        let isLogin = LaunchPolicy.background(NSAppleEventManager.shared().currentAppleEvent)
        UserDefaults.standard.register(defaults: [LaunchPolicy.presentKey: true])
        Preferences.load(bridge)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "显示 SkyMouse", action: #selector(show), keyEquivalent: "0").target = self
        appMenu.addItem(withTitle: "隐藏 SkyMouse", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 SkyMouse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let menu = NSMenu()
        let icon = NSMenuItem()
        menu.addItem(icon)
        icon.submenu = appMenu
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭并退出 SkyMouse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "w")
        let windows = NSMenuItem()
        menu.addItem(windows)
        windows.submenu = windowMenu
        NSApp.mainMenu = menu
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let popup = NSMenu()
        popup.autoenablesItems = false
        status = popup.addItem(withTitle: "", action: nil, keyEquivalent: "")
        status.isEnabled = false
        popup.addItem(.separator())
        popup.addItem(withTitle: "显示设置…", action: #selector(show), keyEquivalent: ",").target = self
        toggle = popup.addItem(withTitle: "", action: #selector(toggleMode), keyEquivalent: "")
        toggle.target = self
        popup.addItem(.separator())
        popup.addItem(withTitle: "退出 SkyMouse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = popup
        bridge.onChange = { [weak self] in self?.refreshMenu() }
        let host = NSHostingController(rootView: Panel(bridge: bridge, background: { [weak self] in
            self?.launches.manual()
            self?.window?.background()
        }))
        window = SettingsWindow(contentViewController: host)
        window.onInput = { [weak self] in self?.launches.input($0) }
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "SkyMouse"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isRestorable = false
        window.configureClose()
        window.center()
        bridge.settingsVisible = { [weak self] in self?.window?.isVisible == true }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(gameChanged(_:)), name: name, object: nil)
        }
        checkPeer()
        guard !conflict else { return }
        bridge.start()
        refreshMenu()
        if !isLogin { show() }
        if let game = PlayWindow.foreground() { presentForGame(game.processIdentifier) }
    }

    private func checkPeer() {
        guard !conflict, let peer = LaunchControl.otherRunning() else { return }
        conflict = true
        applicationWatch = nil
        bridge.stop()
        LaunchControl.report(peer)
        NSApp.terminate(nil)
    }

    @objc private func gameChanged(_ note: Notification) {
        guard let game = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              game.bundleIdentifier == PlayWindow.id else { return }
        let pid = game.processIdentifier
        if note.name == NSWorkspace.didTerminateApplicationNotification {
            if launches.ended(pid) { window.orderOut(nil) }
        } else if note.name == NSWorkspace.didActivateApplicationNotification || game.isActive {
            presentForGame(pid)
        }
    }

    private func presentForGame(_ pid: pid_t) {
        guard launches.visit(pid, enabled: UserDefaults.standard.bool(forKey: LaunchPolicy.presentKey),
                             visible: window.isVisible || window.isMiniaturized) else { return }
        // Keep the game's keyboard focus. A normal
        // window falls behind the game on its next click, unlike a floating HUD.
        if let frame = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: frame.minX + 12,
                y: min(frame.maxY, frame.midY + window.frame.height / 2)))
        }
        shownAt = ProcessInfo.processInfo.systemUptime
        bridge.presentationDetail = "随游戏自动显示"
        window.orderFrontRegardless()
        // The game can still be loading, changing Spaces, or hidden beneath
        // this very panel. Never require a successful game hit test to hide it.
        dismissIfReady()
        guard let presentation = launches.automatic else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + LaunchPolicy.displayDuration) { [weak self] in
            self?.dismiss(presentation, reason: "计时结束")
        }
    }

    private func dismiss(_ presentation: LaunchPolicy.Presentation, reason: String) {
        if launches.dismiss(presentation, authorized: bridge.access.ready) {
            window.orderOut(nil)
            let elapsed = ProcessInfo.processInfo.systemUptime - shownAt
            bridge.presentationDetail = window.isVisible ? "已请求收起，窗口仍可见" :
                String(format: "随游戏自动显示，%.2f 秒后收起（%@）", elapsed, reason)
        }
    }

    private func dismissIfReady() {
        guard let presentation = launches.automatic else { return }
        // Keep permission setup open until the user finishes with it.
        if !bridge.access.ready || bridge.state == .ready || bridge.state == .locked || bridge.state == .menu {
            dismiss(presentation, reason: "游戏就绪")
        }
    }

    func refreshMenu() {
        dismissIfReady()
        let text = "SkyMouse " + LaunchControl.label + " · " + bridge.state.rawValue
        item.button?.toolTip = text
        let symbol = bridge.state == .locked ? "scope" : (bridge.enabled ? "computermouse" : "pause.circle")
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)
        status.title = text
        toggle.isEnabled = bridge.access.ready
        toggle.title = bridge.enabled ? "暂停鼠标控制" : "启用鼠标控制"
    }
    @objc func toggleMode() {
        guard bridge.access.ready else { show(); return }
        bridge.enabled.toggle()
        refreshMenu()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if !conflict && !bridge.access.ready { bridge.retry() }
    }
    func applicationDidResignActive(_ notification: Notification) {
        if !conflict && bridge.access.ready { Preferences.save(bridge) }
    }
    @objc func show() {
        guard let window else { return }
        launches.manual()
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        applicationWatch = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        bridge.stop()
        if !conflict && bridge.access.ready { Preferences.save(bridge) }
    }
}

@main
enum SkyMouse {
    static func main() {
        if CommandLine.arguments.contains("--check") {
            let factory = ScrollOutput()
            let point = CGPoint(x: 321, y: 234)
            guard ZoomRoute.saved(nil) == .classic, ZoomRoute.saved("双指捏合") == .classic else { exit(1) }
            for direction in [-1,1] {
                var classic = ClassicZoom()
                let events = classic.turn(direction, now: 1, reverse: false)
                guard events.map(\.phase) == [.begin, .change],
                      events[1].amount == -Double(direction) * 0.065,
                      classic.deadline == 1 + 0.105,
                      let end = classic.finish(), end.phase == .end, classic.finish() == nil else { exit(1) }
                for sample in events + [end] {
                    guard let event = sample.event(source: factory.source, at: point),
                          NSEvent(cgEvent: event)?.type == .magnify,
                          event.location == point else { print("经典缩放检查失败"); exit(1) }
                }
            }
            for dx: Int32 in [-7,0,7] {
                let motion = Pulse(x: dx, y: 2, phase: .began)
                guard let scroll = factory.event(motion, at: point, independent: true),
                      let native = NSEvent(cgEvent: scroll), native.type == .scrollWheel,
                      native.hasPreciseScrollingDeltas, native.phase.isEmpty, native.momentumPhase.isEmpty,
                      native.scrollingDeltaX == CGFloat(dx), native.scrollingDeltaY == 2,
                      factory.event(Pulse(x: 0, y: 0, phase: .ended), at: point, independent: true) == nil else {
                    print("独立滚动构造检查失败"); exit(1)
                }
            }
            let phases: [(CGScrollPhase, NSEvent.Phase)] = [(.began, .began), (.changed, .changed), (.ended, .ended)]
            for (q, ns) in phases {
                for (x,y): (Int32,Int32) in [(-7,3), (9,-6), (0,1), (-1,0), (0,0)] {
                    let p = Pulse(x:x, y:y, phase:q)
                    guard let event = factory.event(p, at: point), let native = NSEvent(cgEvent: event),
                          native.type == .scrollWheel, native.hasPreciseScrollingDeltas, native.phase == ns,
                          native.momentumPhase.isEmpty, native.scrollingDeltaX == CGFloat(x),
                          native.scrollingDeltaY == CGFloat(y), event.location == point else {
                        print("事件构造检查失败"); exit(1)
                    }
                }
            }
            for direction in [-1, 1] {
                var zoom = Zoom()
                var events = zoom.turn(direction, now: 1, reverse: false)
                for i in 1...6 {
                    if let e = zoom.advance(at: 1 + Double(i) / 120) { events.append(e) }
                }
                guard let last = zoom.finish(), events.count == 7,
                      abs(events.reduce(0.0, { $0 + $1.amount }) + Double(direction) * 0.065) < 1e-8
                else { print("缩放步长检查失败"); exit(1) }
                events.append(last)
                for sample in events {
                    guard let e = sample.event(source: factory.source, at: point), e.location == point
                    else { print("缩放事件构造失败"); exit(1) }
                }
            }
            var pixels = 0
            for route in [ZoomRoute.pixel, .pixelSystem] {
                for direction in [1,-1] {
                    for reverse in [true,false] {
                        for gain in [1,10,40] {
                            guard let event = factory.wheel(direction, pixels: gain, reverse: reverse,
                                                            route: route, at:point),
                                  let n = NSEvent(cgEvent:event), n.type == .scrollWheel,
                                  n.hasPreciseScrollingDeltas, n.phase.isEmpty, n.momentumPhase.isEmpty,
                                  n.scrollingDeltaX == 0, n.scrollingDeltaY == CGFloat(direction * gain * (reverse ? -1 : 1)),
                                  event.getIntegerValueField(.scrollWheelEventScrollCount) == (route == .pixel ? 1 : 0),
                                  event.location == point, event.flags.isEmpty else {
                                print("像素滚轮检查失败"); exit(1)
                            }
                            pixels += 1
                        }
                    }
                }
            }
            print("\(pixels) 个像素缩放、6 个经典捏合、3 个独立滚动、15 个双轴滚动和 16 个平滑缩放事件通过 AppKit 校验，未发送事件。")
            return
        }
        // A second cooperating instance never loads or saves preferences,
        // starts a capture, registers a login item, or touches a HID device.
        let lease: ControllerLease
        do { lease = try ControllerLease() }
        catch ControllerLease.Failure.busy { return }
        catch {
            _ = NSApplication.shared
            LaunchControl.showError("无法确认 SkyMouse 是否已在运行", "为避免重复接管鼠标，本次未启动。请检查当前用户的应用支持目录是否可写。")
            return
        }
        defer { withExtendedLifetime(lease) {} }
        let app = NSApplication.shared
        guard let identity = ReleaseIdentity.current, identity.permitsLaunch(CommandLine.arguments) else {
            LaunchControl.showError("版本核对失败", "原来的应用已移动或被替换。本次没有接管鼠标。")
            return
        }
        guard LaunchControl.check(identity) else { return }
        let delegate = Delegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
