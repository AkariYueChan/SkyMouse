import AppKit
import Darwin
import MachO

// A short-lived command-line helper inside the signed app. No app delegate,
// preferences, permission requests, input handles, or path supplied by the user.
@main
struct SkyMouseRelaunch {
    static func ownURL() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0, size < 65536 else { return nil }
        var chars = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&chars, &size) == 0 else { return nil }
        return ReleaseIdentity.canonical(URL(fileURLWithPath: String(cString: chars)))
    }

    @MainActor static func failed() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.messageText = "未能重新打开原来的 SkyMouse"
        alert.informativeText = "可能有其他版本正在运行，或原来的应用已被替换。为避免改开其他版本，请退出多余副本，再从原位置打开 SkyMouse。"
        app.activate(ignoringOtherApps: true)
        alert.runModal()
        exit(1)
    }

    @MainActor static func main() {
        let args = CommandLine.arguments
        guard let helper = ownURL() else { exit(2) }
        let root = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if args.count == 2, args[1] == "--check" {
            guard let app = ReleaseIdentity.read(root),
                  app.restartTarget(helperPath: helper, ticket: app.ticket) == root else { exit(2) }
            print("重启助手已核对 " + app.label + " 和原应用路径，未启动应用。")
            return
        }
        guard args.count == 3, let parent = pid_t(args[1]), parent > 1 else { exit(2) }
        guard let app = ReleaseIdentity.read(root), app.helper.path == helper.path,
              app.matches(args[2]) else { failed() }
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        // getppid may already be 1 if termination was faster than exec.
        while getppid() == parent || kill(parent, 0) == 0 {
            if ProcessInfo.processInfo.systemUptime >= deadline { failed() }
            usleep(50_000)
        }
        guard errno == ESRCH else { failed() }
        let workspace = NSWorkspace.shared
        let grace = ProcessInfo.processInfo.systemUptime + 2
        while ReleaseIdentity.controllers(except: getpid()).contains(where: { $0.processIdentifier == parent }),
              ProcessInfo.processInfo.systemUptime < grace {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        guard ReleaseIdentity.controllers(except: getpid()).isEmpty, app.duplicates.isEmpty,
              let target = app.restartTarget(helperPath: helper, ticket: args[2]) else { failed() }
        workspace.openApplication(at: target, configuration: app.configuration()) { running, error in
            guard error == nil, let running, !running.isTerminated, running.processIdentifier != parent,
                  running.processIdentifier != getpid(), running.bundleIdentifier == app.identifier,
                  let url = running.bundleURL, ReleaseIdentity.canonical(url).path == app.path,
                  ReleaseIdentity.read(url) == app else {
                DispatchQueue.main.async { failed() }
                return
            }
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(1) }
        RunLoop.main.run()
    }
}
