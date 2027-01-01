import SwiftUI
import AppKit

// One action at a time. A successful request is never treated as a grant.
// Returning from Settings or relaunching recomputes the next missing step.
struct PermissionGuide: View {
    let bridge: Bridge
    let access: SetupAccess
    let system: PrivacySystem
    @Environment(\.colorScheme) private var scheme
    @State private var selected: SetupPermission?
    @State private var requested: SetupPermission?
    @State private var showingHelp = false
    @State private var scopeHelp = false
    @State private var checkMessage = ""
    @State private var failedToOpen = false

    private var step: SetupPermission {
        if let selected, !access.granted(selected) { return selected }
        return access.firstMissing ?? .accessibility
    }
    private var limited: Bool { step == .accessibility && access.limited }
    private var protectedControl: Bool { step == .accessibility && system.usesAppScope }
    private var detailColor: Color { .primary.opacity(scheme == .dark ? 0.78 : 0.72) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("设置游戏鼠标").font(.system(size: 23, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("完成三项授权后自动进入主页。系统提示重启时，请先选「稍后」。")
                            .foregroundStyle(detailColor)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        } label: {
                            Label(LaunchControl.label + " · 在访达中显示", systemImage: "folder")
                        }.buttonStyle(.link).help(Bundle.main.bundleURL.path)
                    }
                    HStack(spacing: 8) {
                        ForEach(SetupPermission.allCases, id: \.self) { permission in
                            stepButton(permission)
                        }
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("系统设置  ›  " + system.privacyTitle)
                                    .font(.system(size: 12)).foregroundStyle(detailColor)
                                Text(step.title(on: system)).font(.system(size: 18, weight: .semibold))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            Spacer()
                            if limited {
                                Label("权限不足", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange).font(.headline)
                            }
                        }
                        Text(limited ? "系统允许访问界面，但还不允许发送按键和滚动。鼠标控制暂未启用。" : step.purpose)
                            .foregroundStyle(detailColor).fixedSize(horizontal: false, vertical: true)
                        Divider()
                        ForEach(Array(step.instructions(on: system, limited: limited).enumerated()), id: \.offset) { index, text in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Text("\(index + 1).").monospacedDigit().fontWeight(.semibold)
                                    .foregroundStyle(.secondary)
                                Text(text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if protectedControl {
                            Button { scopeHelp = true; showingHelp = true } label: {
                                Label("查看两种授权方式及风险", systemImage: "info.circle")
                            }.buttonStyle(.link)
                        }
                        Button {
                            guard LaunchControl.permissionActionAllowed() else { return }
                            checkMessage = ""
                            requested = step
                            failedToOpen = !bridge.request(step)
                        } label: {
                            Label(requested == step ? "再次打开系统设置" : "打开「\(step.title(on: system))」",
                                  systemImage: "arrow.up.forward.square")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                        if failedToOpen {
                            Text("未能打开系统设置，请按上方路径手动前往。").foregroundStyle(.orange)
                        } else if !checkMessage.isEmpty {
                            Text(checkMessage).foregroundStyle(detailColor)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(scheme == .dark ? Color.white.opacity(0.06) : .white,
                                in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.08)))
                    VStack(alignment: .leading, spacing: 9) {
                        Label("只在本机识别游戏窗口，不保存画面、不上传、不录音。", systemImage: "hand.raised")
                            .font(.system(size: 12)).foregroundStyle(detailColor)
                        Button("找不到 SkyMouse，或开关已打开却没有生效？") {
                            scopeHelp = false
                            showingHelp = true
                        }
                            .buttonStyle(.link)
                    }.padding(.horizontal, 3)
                }
                .padding(.horizontal, 24).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize).id(step)
            Divider()
            HStack {
                Button("退出 SkyMouse") { NSApp.terminate(nil) }
                Spacer()
                Button("重启此版本") { LaunchControl.restart() }
                    .help("只重新打开此处的程序\n" + Bundle.main.bundleURL.path)
                Button {
                    bridge.retry()
                    failedToOpen = false
                    checkMessage = "若开关已经打开，请点「重启此版本」。"
                } label: {
                    Label("重新检查", systemImage: "arrow.clockwise")
                }
            }.controlSize(.large).padding(.horizontal, 24).frame(height: 60)
        }
        .onChange(of: access) { _, _ in
            selected = nil
            requested = nil
            checkMessage = ""
            failedToOpen = false
            showingHelp = false
        }
        .sheet(isPresented: $showingHelp) { permissionHelp }
    }

    private func stepButton(_ permission: SetupPermission) -> some View {
        let done = access.granted(permission), current = step == permission
        let color = done ? Color.green : (current ? Color.accentColor : .secondary)
        return Button {
            guard !done else { return }
            selected = permission
            checkMessage = ""
            failedToOpen = false
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    Circle().fill(current ? color : color.opacity(0.14))
                    if done {
                        Image(systemName: "checkmark").foregroundStyle(color)
                    } else {
                        Text("\(permission.rawValue + 1)").monospacedDigit()
                            .foregroundStyle(current ? .white : color)
                    }
                }.frame(width: 22, height: 22)
                Text(permission.shortTitle).foregroundStyle(current ? Color.primary : detailColor)
            }.font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                .background(color.opacity(current ? 0.11 : 0.055), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(color.opacity(current ? 0.46 : 0.08)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).allowsHitTesting(!done)
            .accessibilityRemoveTraits(done ? .isButton : [])
            .accessibilityAddTraits(done ? .isStaticText : [])
            .accessibilityLabel("第 \(permission.rawValue + 1) 项，" + permission.shortTitle)
            .accessibilityValue(done ? "已开启" : (current ? "当前步骤" : "未开启"))
    }

    private var permissionHelp: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(step.title(on: system)).font(.title2.bold())
            if scopeHelp {
                Text("只允许控制《光·遇》").font(.headline)
                Text("选择「选取 App」，添加《光·遇》，再选「先询问」或「随时」。这种授权范围较小，但系统可能阻止 SkyMouse 拦截移动或发送按键和滚动。若检测未通过，鼠标控制会保持关闭。")
                Text("允许完整控制").font(.headline)
                Text("此范围允许应用控制整台 Mac，访问其他窗口、个人数据和键盘输入。只有在充分了解风险且信任此版本时才考虑。你也可以保留当前权限并退出。")
                Text("如决定更改，选中原有的 SkyMouse 条目并点「−」，再点「＋」添加。选择「绕过系统保护」，逐项阅读系统警告，自行决定是否允许「系统与 App 保护覆盖」并认证。无需完全磁盘访问权限。")
                Link("阅读 Apple 的权限说明", destination: URL(string: "https://support.apple.com/zh-cn/149699")!)
            } else {
                Text("列表里没有 SkyMouse").font(.headline)
                Text("点下方按钮，在访达中定位当前应用。回到系统设置，点对应列表的「＋」并添加这个 SkyMouse.app。")
                Text("开启后没有生效").font(.headline)
                Text("请先点「重启此版本」。若更新后系统仍保留旧记录，仅选中旧的 SkyMouse，点「−」移除，再点「＋」添加当前版本。")
                if protectedControl {
                    Text("如果已经选择了《光·遇》，仍提示权限不足，可返回查看两种授权方式和各自风险。")
                }
            }
            HStack {
                Button("在访达中显示 SkyMouse") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                Spacer()
                Button("返回引导") { showingHelp = false }.keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
        .padding(24).frame(width: 484)
    }
}
