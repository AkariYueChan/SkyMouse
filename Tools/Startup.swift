import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

// The red close button is a quit request. Explicit background mode and the
// brief preview shown at game launch only change window visibility.
@MainActor
final class SettingsWindow: NSWindow, NSWindowDelegate {
    var onInput: ((NSEvent.EventType) -> Void)?
    var quit: () -> Void = { NSApp.terminate(nil) }

    func configureClose() {
        delegate = self
        standardWindowButton(.closeButton)?.toolTip = "退出 SkyMouse 并释放鼠标"
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === self else { return true }
        quit()
        return false
    }
    func background() { orderOut(nil) }
    override func sendEvent(_ event: NSEvent) {
        onInput?(event.type)
        super.sendEvent(event)
    }
}

// Registration is a preference for a future login. Only the launch event tells
// us how this particular process was opened.
struct LaunchPolicy {
    static let presentKey = "SkyMouse.ShowWhenGameStarts"
    static let displayDuration: TimeInterval = 2.4
    static func background(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass,
              event.eventID == kAEOpenApplication,
              let reason = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue else { return false }
        return reason == keyAELaunchedAsLogInItem || reason == keyAELaunchedAsServiceItem
    }

    struct Presentation: Equatable {
        let pid: pid_t
        let generation: UInt64
    }
    private var generation: UInt64 = 0
    private(set) var seen: Set<pid_t> = []
    private(set) var automatic: Presentation?

    // Only consume a launch when the game actually reaches the foreground.
    // Re-activating an existing game, switching Spaces or closing the settings
    // window must never reopen it.
    mutating func visit(_ pid: pid_t, enabled: Bool, visible: Bool) -> Bool {
        guard pid > 0, seen.insert(pid).inserted, enabled, !visible else { return false }
        generation &+= 1
        automatic = Presentation(pid: pid, generation: generation)
        return true
    }
    mutating func manual() { automatic = nil }
    mutating func input(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel:
            manual()
        default: break
        }
    }
    // Retire a presentation before hiding it. In particular, a delayed callback
    // must not hide a reopened panel, even if the game reuses its previous PID.
    mutating func dismiss(_ presentation: Presentation, authorized: Bool) -> Bool {
        guard automatic == presentation else { return false }
        automatic = nil
        return authorized
    }
    mutating func ended(_ pid: pid_t) -> Bool {
        seen.remove(pid)
        guard automatic?.pid == pid else { return false }
        automatic = nil
        return true
    }
}

@MainActor
final class LoginSettings: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var failure: String?
    private let service: SMAppService?

    init() {
        // The offscreen renderer has no application bundle or login item.
        service = Bundle.main.bundleURL.pathExtension == "app" ? SMAppService.mainApp : nil
        refresh()
    }

    var enabled: Bool { status == .enabled }
    var hint: String {
        if let failure { return failure }
        switch status {
        case .enabled: return "已开启。登录后可从程序坞或菜单栏打开设置。"
        case .requiresApproval: return "请在系统的「登录项」中允许 SkyMouse。"
        case .notFound: return "系统找不到应用。请从固定位置重新打开 SkyMouse。"
        case .notRegistered: return "登录 Mac 后在后台运行，不弹出设置窗口。"
        @unknown default: return "请在「系统设置」中检查登录项。"
        }
    }
    func refresh() {
        guard let service else { return }
        let current = service.status
        if current != status {
            status = current
            failure = nil
        }
    }
    func setEnabled(_ requested: Bool) {
        guard let service else { return }
        refresh()
        failure = nil
        if requested && status == .requiresApproval { openSettings(); return }
        if requested == enabled && status != .requiresApproval { return }
        do {
            if requested { try service.register() }
            else { try service.unregister() }
            refresh()
        } catch {
            refresh()
            if status != .requiresApproval && enabled != requested {
                failure = "设置未生效。请检查系统登录项（\(error._code)）。"
            }
        }
    }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
