import Foundation

// 27.3 split the old panel. SkyMouse is a mouse mapper without an
// assistive-technology designation. It must use the app-control panel.
struct PrivacySystem: Equatable {
    let major: Int
    let minor: Int
    static let current: Self = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return Self(major: version.majorVersion, minor: version.minorVersion)
    }()
    var label: String { "macOS \(major).\(minor)" }
    var usesAppScope: Bool { major > 27 || (major == 27 && minor >= 3) }
    var controlTitle: String {
        if usesAppScope { return "系统与 App 保护覆盖" }
        return major >= 27 ? "设备控制和数据访问" : "辅助功能"
    }
    var privacyTitle: String { major >= 27 ? "隐私与安全" : "隐私与安全性" }
    var settingsRoot: String {
        major >= 27 ? "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
                    : "x-apple.systempreferences:com.apple.preference.security"
    }
}

enum SetupPermission: Int, CaseIterable {
    case accessibility, input, screen
    var shortTitle: String {
        switch self {
        case .accessibility: return "控制游戏"
        case .input: return "读取鼠标"
        case .screen: return "识别菜单"
        }
    }
    func title(on system: PrivacySystem) -> String {
        switch self {
        case .accessibility: return system.controlTitle
        case .input: return "输入监控"
        case .screen: return "录屏与系统录音"
        }
    }
    var title: String { title(on: .current) }
    var purpose: String {
        switch self {
        case .accessibility: return "将鼠标移动、点击和滚轮转换成转向、互动和缩放。"
        case .input: return "识别正在使用的外接鼠标，并读取位移、按键和滚轮。"
        case .screen: return "检测《光·遇》的菜单和聊天框，打开时显示光标，关闭后恢复转向。"
        }
    }
    func instructions(on system: PrivacySystem, limited: Bool) -> [String] {
        switch self {
        case .accessibility where system.usesAppScope:
            return [
                limited ? "检查 SkyMouse 的控制范围。若只选了《光·遇》，请查看下方的权限说明。"
                        : "点「＋」，从最近请求中选 SkyMouse，或手动添加 SkyMouse.app。",
                limited ? "若已调整控制范围，请点下方「重启此版本」再检查。"
                        : "「选取 App」能把范围限制在《光·遇》，但可能无法发送操作。请先了解下方两种授权的区别。"
            ]
        case .accessibility where system.major >= 27:
            return ["在「设备控制和数据访问」中开启 SkyMouse。没有条目时点「＋」添加。",
                    "核对系统列出的控制范围，确认你信任这个应用后再认证。"]
        case .accessibility:
            return ["在右侧列表中打开 SkyMouse 的开关。",
                    "按系统提示用触控 ID 或密码确认，再回到 SkyMouse。"]
        case .input:
            return ["打开 SkyMouse 旁边的开关。没有条目时点「＋」添加。",
                    "系统提示重启时选「稍后」，再回这里点「重启此版本」。"]
        case .screen:
            return ["在上方的录屏列表中开启 SkyMouse。「仅系统录音」无法识别菜单。",
                    system.major == 14 ? "系统提示重启时选「稍后」，再回这里点「重启此版本」。"
                                        : "如需确认录屏，请按系统提示操作。重启时选「稍后」，再回这里点「重启此版本」。"]
        }
    }
    var pane: String {
        switch self {
        case .accessibility: return "Privacy_Accessibility"
        case .input: return "Privacy_ListenEvent"
        case .screen: return "Privacy_ScreenCapture"
        }
    }
    // Pane URLs are best effort; the guide always gives a manual route.
    func settingsURLs(on system: PrivacySystem) -> [URL] {
        let classic = "x-apple.systempreferences:com.apple.preference.security"
        var roots = [system.settingsRoot + "?" + pane]
        if system.major >= 27 { roots.append(classic + "?" + pane) }
        roots.append(system.settingsRoot)
        return roots.compactMap(URL.init(string:))
    }
}

// AX trust may be true for only one app. An active event tap also needs
// permission to post events, even if the user granted the game AX access.
struct SetupAccess: Equatable {
    let trusted: Bool
    let posting: Bool
    let input: Bool
    let screen: Bool
    var accessibility: Bool { trusted && posting }
    var limited: Bool { trusted && !posting }
    var ready: Bool { accessibility && input && screen }
    var count: Int { SetupPermission.allCases.filter(granted).count }
    var firstMissing: SetupPermission? { SetupPermission.allCases.first { !granted($0) } }
    func granted(_ permission: SetupPermission) -> Bool {
        switch permission {
        case .accessibility: return accessibility
        case .input: return input
        case .screen: return screen
        }
    }
}
