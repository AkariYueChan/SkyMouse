import AppKit

@MainActor
enum LaunchControl {
    static var label: String { ReleaseIdentity.current?.label ?? "v1.3 · 构建 13.0" }

    static func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    static func otherRunning() -> NSRunningApplication? {
        // We already hold the lock. Never infer a peer's loaded code from
        // its current Info.plist, which may have been replaced in place.
        ReleaseIdentity.controllers(except: getpid()).first
    }

    static func report(_ other: NSRunningApplication) {
        let location = other.bundleURL.map { "另一个程序位于\n" + $0.path } ?? ""
        showError("另一个 SkyMouse 正在运行",
                  "本次鼠标控制已停止。请先退出其他版本，再从固定位置打开所需版本。\n" + location)
    }

    // Do not ask for grants or let System Settings choose between copies.
    // No data is removed automatically, even from an older signed version.
    static func check(_ identity: ReleaseIdentity) -> Bool {
        guard ReleaseIdentity.read(identity.url) == identity else {
            showError("应用文件发生了变化", "请退出后从原位置打开正确的版本。")
            return false
        }
        if let other = otherRunning() { report(other); return false }
        let copies = identity.duplicates
        guard !copies.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "发现多份 SkyMouse"
        let paths = copies.prefix(3).map(\.path).joined(separator: "\n")
        alert.informativeText = "当前打开 " + identity.label + "\n" + identity.path +
            "\n\n为避免授权后换成另一版，请只保留一份可运行的应用。把不用的副本压缩归档，移走解压的副本，再打开当前版本。\n\n其他位置\n" + paths
        alert.addButton(withTitle: "在访达中显示其他副本")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting(copies)
        }
        return false
    }

    static func permissionActionAllowed() -> Bool {
        guard let identity = ReleaseIdentity.current else { return false }
        return check(identity)
    }

    private static var relaunching = false
    static func restart() {
        guard !relaunching, let identity = ReleaseIdentity.current, check(identity) else { return }
        relaunching = true
        let task = Process()
        task.executableURL = identity.helper
        task.arguments = [String(getpid()), identity.ticket]
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch {
            relaunching = false
            showError("无法重启当前版本", "请先退出 SkyMouse，再从此处打开。\n" + identity.path)
        }
    }
}
