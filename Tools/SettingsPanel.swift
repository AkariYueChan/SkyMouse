import AppKit
import SwiftUI

// Only the live permission snapshot selects the production screen.
struct Panel: View {
    @ObservedObject var bridge: Bridge
    let background: () -> Void
    var body: some View {
        SettingsPanel(bridge: bridge, access: bridge.access, background: background)
    }
}

enum SettingsPage { case home, guide, advanced, diagnostics }

struct SettingsPanel: View {
    @ObservedObject var bridge: Bridge
    let access: SetupAccess
    @State var page: SettingsPage = .home
    var system: PrivacySystem = .current
    var background: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var login = LoginSettings()
    @AppStorage(LaunchPolicy.presentKey) private var presentWithGame = true
    private var key: String { bridge.cursorKey.rawValue }
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3"
    }
    private var height: CGFloat { min(672, (NSScreen.main?.visibleFrame.height ?? 720) - 44) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !access.ready {
                PermissionGuide(bridge: bridge, access: access, system: system)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch page {
                        case .home: home
                        case .guide: guide
                        case .advanced: advanced
                        case .diagnostics: diagnostics
                        }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollBounceBehavior(.basedOnSize).id(page)
                Divider()
                footer
            }
        }
        .frame(width: 552, height: height)
        .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.953, green: 0.962, blue: 0.978))
        .onChange(of: access.ready) { _, _ in
            page = .home
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 4) {
                Text("SkyMouse").font(.system(size: 25, weight: .bold, design: .rounded))
                Text("v" + version).font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .offset(y: -1)
                    .help(LaunchControl.label + "\n" + Bundle.main.bundleURL.path)
                    .accessibilityLabel("版本 " + version)
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            Spacer()
            if !access.ready {
                Text("\(system.label)   ·   已开启 \(access.count) / 3 项").monospacedDigit().foregroundStyle(.secondary)
            } else {
                // One fixed place for navigation on every page.
                ChoiceBar("页面", selection: section, options: [
                    (.home, "主页"), (.guide, "使用说明"), (.advanced, "高级设置")
                ]).frame(width: 226)
                    .background {
                        if page != .home {
                            Button("返回主页") { page = .home }.keyboardShortcut(.cancelAction)
                                .opacity(0).accessibilityHidden(true)
                        }
                    }
            }
        }
        .padding(.leading, 19).padding(.trailing, 26).padding(.top, 4).padding(.bottom, 14)
    }

    // Diagnostics is the second tab of the advanced section.
    private var section: Binding<SettingsPage> {
        Binding(get: { page == .diagnostics ? .advanced : page }, set: { page = $0 })
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button("退出 SkyMouse") { NSApp.terminate(nil) }.buttonStyle(.borderless)
            Spacer()
            Text("关闭窗口会退出应用").font(.callout).foregroundStyle(.secondary)
            Button("后台运行", action: background)
                .buttonStyle(.bordered)
                .help("继续控制游戏。点程序坞图标或菜单栏的鼠标图标可重新打开。")
        }.controlSize(.large).padding(.horizontal, 24).frame(height: 62)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty {
                Text(title).font(.system(size: 15, weight: .semibold)).padding(.leading, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.84),
                            in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(contrast == .increased ? 0.4 : 0.075)))
        }
    }

    private func hint(_ value: String) -> some View {
        Text(value).font(.system(size: 12)).foregroundStyle(.primary.opacity(scheme == .dark ? 0.74 : 0.72))
            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    // The title is visual only: every control carries its own accessible name.
    private func row<Control: View>(_ symbol: String, _ title: String, _ subtitle: String = "",
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.sky).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium).accessibilityHidden(true)
                if !subtitle.isEmpty { hint(subtitle) }
            }
            Spacer(minLength: 0)
            control().labelsHidden()
        }.padding(.vertical, 8).frame(minHeight: 48)
    }

    private var line: some View { Divider().opacity(0.66).padding(.leading, 31) }

    // MARK: - Home
    private var status: (String, String) {
        if !bridge.enabled { return ("鼠标控制已暂停", "鼠标恢复普通用法，打开开关即可继续。") }
        switch bridge.state {
        case .preparing: return ("鼠标可以自由移动", "请先处理系统提示。进入游戏场景后再开始控制。")
        case .failed: return ("暂时无法控制鼠标", "请检查「\(system.controlTitle)」和「输入监控」。")
        case .locked: return ("正在控制视角", "需要点击时，按住 \(key) 找回光标。")
        case .menu: return ("已显示光标", "回到游戏画面后，继续转动视角。")
        case .preview: return ("正在测试鼠标", "按 Esc 停止测试。")
        default: return ("鼠标控制已开启", "切回《光·遇》就能使用。")
        }
    }

    // Night sky while running, plain slate while paused.
    private var hero: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text(status.0).font(.system(size: 22, weight: .semibold))
                Text(status.1).font(.system(size: 13)).foregroundStyle(.white.opacity(0.94))
                    .fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if bridge.enabled && bridge.state == .failed {
                Button { bridge.retry() } label: {
                    Text("重新检查").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.06, green: 0.16, blue: 0.34))
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(.white, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain)
            }
            Toggle("启用鼠标控制", isOn: $bridge.enabled).toggleStyle(PowerSwitch())
        }
        .foregroundStyle(.white).padding(.horizontal, 22)
        .frame(minHeight: 100)
        .background { NightSky(lit: bridge.enabled) }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder private var home: some View {
        hero
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("在游戏里").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                HStack(spacing: 6) {
                    hint("长按")
                    KeyCap("Esc")
                    hint("退出视角模式")
                }.accessibilityElement(children: .combine)
            }.padding(.horizontal, 3)
            HStack(spacing: 12) {
                tile("转动视角", bridge.rightClick ? "单击右键开始\n再次单击结束" : "进入游戏画面\n直接移动鼠标") {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left")
                        MouseGlyph(rightButton: bridge.rightClick).frame(width: 25, height: 38)
                        Image(systemName: "chevron.right")
                    }.font(.system(size: 11, weight: .bold))
                } control: {
                    ChoiceBar("如何开始转向", selection: $bridge.rightClick,
                              options: [(false, "自动开始"), (true, "单击右键")])
                }
                tile("找回光标", "按住 \(key) 显示\n松开继续转向") {
                    HStack(alignment: .bottom, spacing: 3) {
                        KeyCap(bridge.cursorKey.symbol, size: 19)
                        Image(systemName: "cursorarrow").font(.system(size: 20, weight: .medium)).offset(y: 5)
                    }
                } control: {
                    ChoiceBar("按住哪个键显示光标", selection: $bridge.cursorKey,
                              options: CursorKey.allCases.map { ($0, $0.symbol + " " + $0.rawValue) })
                }
            }
        }
        group("手感") {
            sensitivity
            Divider().opacity(0.66)
            HStack(alignment: .top, spacing: 16) {
                direction("arrow.right", "鼠标向右移", $bridge.invertX, "向右看", "向左看")
                direction("arrow.up", "鼠标向上移", $bridge.invertY, "向上看", "向下看")
                if bridge.lockExternal {
                    direction("arrow.up.and.down", "滚轮向上滚", $bridge.reverseWheel, "拉近", "拉远", first: false)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        directionTitle("arrow.up.and.down", "滚轮缩放未启用")
                        Button("去高级设置") { page = .advanced }
                            .help("开启「锁定外接鼠标」后，可以用滚轮缩放镜头。")
                            .accessibilityHint("开启「锁定外接鼠标」后，可以用滚轮缩放镜头。")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(.vertical, 14)
        }
    }

    private func tile<Art: View, Control: View>(_ title: String, _ detail: String,
                                                @ViewBuilder art: () -> Art,
                                                @ViewBuilder control: () -> Control) -> some View {
        group("") {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 13) {
                    art().foregroundStyle(Color.sky).frame(width: 72, height: 60)
                        .background(Color.sky.opacity(scheme == .dark ? 0.15 : 0.10),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        hint(detail)
                    }.accessibilityElement(children: .combine)
                }
                control()
            }.padding(.vertical, 15)
        }
    }

    private func setGain(_ value: Double) {
        bridge.gain = min(4, max(0.1, (value / 0.05).rounded() * 0.05))
    }
    private var sensitivity: some View {
        let amount = String(format: "%.2f", bridge.gain)
        return VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text("转向灵敏度").fontWeight(.medium).accessibilityHidden(true)
                Spacer()
                if abs(bridge.gain - 1) > 0.001 {
                    Button("恢复默认") { bridge.gain = 1 }.buttonStyle(.borderless).foregroundStyle(Color.sky)
                        .help("恢复到 1.00×").accessibilityLabel("恢复默认灵敏度")
                }
                Text(amount + "×").font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    .accessibilityHidden(true)
            }.frame(height: 26)
            HStack(spacing: 12) {
                Button("慢一点") { setGain(bridge.gain - 0.05) }.accessibilityLabel("降低转向灵敏度")
                    .disabled(bridge.gain <= 0.101)
                // Snap in the binding: a native step would draw 79 tick marks.
                Slider(value: Binding(get: { bridge.gain }, set: { setGain($0) }), in: 0.1...4)
                    .tint(Color.sky)
                    .accessibilityRepresentation {
                        Slider(value: $bridge.gain, in: 0.1...4, step: 0.05) { Text("转向灵敏度") }
                            .accessibilityValue(amount + " 倍")
                    }
                Button("快一点") { setGain(bridge.gain + 0.05) }.accessibilityLabel("提高转向灵敏度")
                    .disabled(bridge.gain >= 3.999)
            }.buttonRepeatBehavior(.enabled)
        }.padding(.vertical, 14)
    }

    private func directionTitle(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.sky)
                .frame(width: 14).accessibilityHidden(true)
            Text(title).fontWeight(.medium)
        }
    }
    private func direction(_ icon: String, _ title: String, _ value: Binding<Bool>,
                           _ normal: String, _ reverse: String, first: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            directionTitle(icon, title).accessibilityHidden(true)
            ChoiceBar(title, selection: value, options: [(first, normal), (!first, reverse)])
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Help and secondary pages
    @ViewBuilder private var guide: some View {
        group("转动视角与互动") {
            if bridge.rightClick {
                action("单击", ["右键"], "开始或结束转向", "开始后移动鼠标转动视角。单击左键也会结束。")
                Divider()
                action("按", ["W", "A", "S", "D"], "走动", "F 互动，Q 鸣叫，与平时一样。")
            } else {
                action("移动", ["鼠标"], "转动视角", "进入游戏画面就会开始。W、A、S、D 照常走动。")
                if bridge.lockExternal {
                    Divider()
                    action("单击", ["左键"], "互动", "相当于按 F。")
                    Divider()
                    action("单击", ["右键"], "鸣叫", "相当于按 Q。按住右键可以大叫。")
                }
            }
            if bridge.lockExternal {
                Divider()
                action("滚动", ["滚轮"], "缩放镜头",
                       (bridge.reverseWheel ? "上滚拉远，下滚拉近。" : "上滚拉近，下滚拉远。") + "显示光标后恢复普通滚动。")
            }
        }
        group("光标与菜单") {
            action("按住", [bridge.cursorKey.symbol + " " + key], "找回光标", "可以点击菜单或移出窗口。松开并回到游戏画面后，继续转向。")
            Divider()
            action("按住", ["Z"], "使用快捷菜单", "按住时显示光标，松开后收起菜单。")
            Divider()
            action("按", ["C", "E", "F", "G"], "聊天、动作与互动菜单", bridge.returnMode == .visual
                   ? "打开后显示光标，关闭后恢复转向。按 F 点火时照常转向。" : menuHint)
            Divider()
            action("长按", ["Esc"], "退出视角模式", "切出游戏再切回，即可重新开始。轻按仍是打开或关闭菜单。")
        }
    }
    private func action(_ verb: String, _ keys: [String], _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                hint(verb).padding(.trailing, 2)
                ForEach(keys, id: \.self) { KeyCap($0) }
            }.frame(width: 136, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                hint(detail)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 8).frame(minHeight: 50).accessibilityElement(children: .combine)
    }
    private func record(_ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).fontWeight(.medium).frame(width: 90, alignment: .leading)
            hint(text)
        }.padding(.vertical, 9)
    }

    private var tabs: some View {
        ChoiceBar("高级设置分类", selection: $page,
                  options: [(.advanced, "偏好设置"), (.diagnostics, "测试与诊断")])
    }

    private var menuHint: String {
        switch bridge.returnMode {
        case .visual: return "识别菜单、聊天和弹窗，关闭后自动恢复转向。"
        case .single: return "按一次 Esc 恢复转向，不检查画面。"
        case .two: return "F 或 G 最多记两层，每按一次 Esc 退一层，不检查画面。"
        case .layered: return "F 或 G 增加一层，每按一次 Esc 退一层，不检查画面。"
        }
    }
    @ViewBuilder private var advanced: some View {
        tabs
        group("启动与窗口") {
            row("power", "登录时自动启动", login.hint) {
                if login.status == .requiresApproval || login.failure != nil {
                    Button("检查登录项", action: login.openSettings)
                } else {
                    Toggle("登录时自动启动", isOn: Binding(get: { login.enabled }, set: login.setEnabled))
                        .toggleStyle(.switch).tint(Color.sky)
                }
            }
            line
            row("macwindow.badge.plus", "打开《光·遇》时显示窗口", "每次启动游戏只显示一次，切换应用时不打扰。") {
                Toggle("打开《光·遇》时显示窗口", isOn: $presentWithGame).toggleStyle(.switch).tint(Color.sky)
            }
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
        group("鼠标与菜单") {
            row("lock", "锁定外接鼠标", "关闭后，左右键互动和滚轮缩放也会停用。") {
                Toggle("锁定外接鼠标", isOn: $bridge.lockExternal).toggleStyle(.switch).tint(Color.sky)
            }
            line
            if bridge.lockExternal {
                row("cursorarrow.slash", "转向时隐藏光标", "按住 \(key) 或打开菜单，系统箭头就会出现。") {
                    Toggle("转向时隐藏光标", isOn: $bridge.hideWhileTurning).toggleStyle(.switch).tint(Color.sky)
                }
                line
            }
            row("cursorarrow", "转向和缩放位置", "自动避让时，窗口靠左，全屏靠右下。") {
                Picker("转向和缩放位置", selection: $bridge.gesturePlacement) {
                    ForEach(GesturePlacement.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.frame(width: 154, alignment: .trailing)
            }
            line
            row("macwindow", "关闭菜单后", menuHint) {
                Picker("关闭菜单后", selection: $bridge.returnMode) {
                    ForEach(ReturnMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.frame(width: 154, alignment: .trailing)
            }
        }
        group("流畅度") {
            row("gauge.with.dots.needle.50percent", "流畅优先", "减少重复转向，空闲时降低菜单识别频率。") {
                Toggle("流畅优先", isOn: $bridge.reduceLoad).toggleStyle(.switch).tint(Color.sky)
            }
            line
            row("display", "转向响应", "建议使用「跟随刷新」。") {
                Picker("转向响应", selection: $bridge.response) {
                    ForEach(CameraResponse.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.frame(width: 154, alignment: .trailing)
            }
        }
        if bridge.lockExternal {
            group("滚轮兼容性") {
                row("arrow.up.and.down", "缩放方式", "仅在滚轮无法正常缩放时更改。") {
                    Picker("缩放方式", selection: $bridge.zoomRoute) {
                        ForEach(ZoomRoute.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.frame(width: 154, alignment: .trailing)
                }
                if bridge.zoomRoute.pixelBased {
                    line
                    row("plusminus", "每格缩放幅度") {
                        HStack {
                            Text("\(bridge.wheelPixels) 像素").monospacedDigit().accessibilityHidden(true)
                            Stepper("每格缩放幅度", value: $bridge.wheelPixels, in: 1...40)
                                .accessibilityValue("\(bridge.wheelPixels) 像素")
                        }
                    }
                }
            }
        }
        HStack {
            hint("鼠标设置在下次进入视角模式时生效。").padding(.leading, 3)
            Spacer()
            Button("还原鼠标设置") {
                bridge.lockExternal = true
                bridge.reduceLoad = true
                bridge.response = .synced
                bridge.hideWhileTurning = true
                bridge.gesturePlacement = .automatic
                bridge.returnMode = .visual
                bridge.zoomRoute = .pinch
                bridge.wheelPixels = PixelWheel.standard
            }
        }
    }

    @ViewBuilder private var diagnostics: some View {
        tabs
        group("当前版本") {
            VStack(alignment: .leading, spacing: 9) {
                Text("SkyMouse " + LaunchControl.label).fontWeight(.semibold)
                Text(Bundle.main.bundleURL.path).font(.caption)
                    .foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                    Button("重启此版本") { LaunchControl.restart() }
                }
            }.padding(.vertical, 12)
        }
        group("在游戏里测试") {
            VStack(alignment: .leading, spacing: 10) {
                hint("请先在《光·遇》中停在空地上。测试会切到游戏，按 Esc 即可停止。")
                HStack(spacing: 12) {
                    Button("试转镜头") { bridge.preview() }
                    if bridge.lockExternal {
                        Button("试上滚") { bridge.preview(zoom: 1) }
                        Button("试下滚") { bridge.preview(zoom: -1) }
                    }
                }.disabled(!bridge.canPreview).controlSize(.large)
                if !bridge.enabled { hint("请先在主页启用鼠标控制。") }
                else if !bridge.note.isEmpty { hint(bridge.note) }
            }.padding(.vertical, 14)
        }
        group("最近一次使用") {
            VStack(alignment: .leading, spacing: 0) {
                record("系统权限", "\(system.controlTitle)、输入监控和录屏均已开启。")
                Divider()
                record("鼠标状态", [bridge.state.rawValue, bridge.lockStatus].filter { !$0.isEmpty }.joined(separator: " · "))
                metrics("上次锁定时", [bridge.visibilityDetail])
                metrics("进入菜单", [bridge.revealDetail])
                metrics("光标位置", [bridge.cursorDetail, bridge.inputPositionDetail])
                metrics("启动窗口", [bridge.presentationDetail])
                metrics("转向", [bridge.total > 0 ? "已发送 \(bridge.total) 个事件" : "", bridge.lastTiming, bridge.lastGestures])
                metrics("滚轮", [bridge.lastZoom, bridge.zoomDetail])
                metrics("菜单与弹窗", [bridge.interactionResult, bridge.returnResult, bridge.lastPopup, bridge.lastReturn])
                metrics("画面识别", [bridge.lastCapture])
                metrics("窗口切换", [bridge.windowDetail])
            }.textSelection(.enabled)
        }
        hint("P95 表示 95% 的输入在此时间内发出，不含游戏渲染和显示延迟。").padding(.leading, 3)
    }
    @ViewBuilder private func metrics(_ title: String, _ values: [String]) -> some View {
        let text = values.filter { !$0.isEmpty }.joined(separator: "\n")
        Divider()
        record(title, text.isEmpty ? "暂无记录" : text)
    }
}

// A static, scalable night landscape echoing the app icon.
private struct NightSky: View {
    var lit = true
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            for layer in 0..<3 {
                let x = w - [156.0, 111.0, 72.0][layer]
                let y = h * [0.73, 0.54, 0.79][layer]
                var ridge = Path()
                ridge.move(to: CGPoint(x: x - 154, y: h))
                ridge.addCurve(to: CGPoint(x: x, y: y),
                               control1: CGPoint(x: x - 68, y: h - 2), control2: CGPoint(x: x - 12, y: y))
                ridge.addCurve(to: CGPoint(x: w, y: y + 8),
                               control1: CGPoint(x: x + 16, y: y), control2: CGPoint(x: w - 38, y: h))
                ridge.addLine(to: CGPoint(x: w, y: h))
                ridge.closeSubpath()
                context.fill(ridge, with: .color([Color.cyan.opacity(0.16), .white.opacity(0.13),
                                                 Color(red: 0.04, green: 0.16, blue: 0.37).opacity(0.36)][layer]))
            }
            for (dx, dy, s) in [(184.0, 23.0, 1.5), (145, 39, 2.5), (83, 17, 1.6), (125, 13, 1.5), (98, 36, 1.5), (163, 32, 1.0)] {
                context.fill(Path(ellipseIn: CGRect(x: w-dx, y: dy, width: s, height: s)), with: .color(.white.opacity(0.76)))
            }
            guard lit else { return }
            var star = context.resolve(Image(systemName: "sparkle"))
            star.shading = .color(Color(red: 1, green: 0.83, blue: 0.48))
            context.draw(star,
                         in: CGRect(x: w - 127, y: 20, width: 14, height: 17))
        }
        .background(LinearGradient(colors: lit ? [Color(red: 0.045, green: 0.12, blue: 0.26),
                                                   Color(red: 0.12, green: 0.32, blue: 0.59),
                                                   Color(red: 0.19, green: 0.44, blue: 0.68)]
                                                : [Color(red: 0.20, green: 0.22, blue: 0.26),
                                                   Color(red: 0.34, green: 0.37, blue: 0.42)],
                                   startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
    }
}

private extension Color {
    // The icon's blue, lightened in dark mode to stay readable on cards.
    static let sky = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.50, green: 0.74, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.11, green: 0.36, blue: 0.70, alpha: 1)
    })
}

// Full-width choice whose selection stays obvious even in an inactive window.
private struct ChoiceBar<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(Value, String)]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ label: String, selection: Binding<Value>, options: [(Value, String)]) {
        self.label = label
        _selection = selection
        self.options = options
    }
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let selected = value == selection
                let pill = RoundedRectangle(cornerRadius: 6, style: .continuous)
                Button { if !selected { selection = value } } label: {
                    Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(.primary.opacity(selected ? 1 : 0.72))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 26)
                        .background {
                            if selected {
                                pill.fill(scheme == .dark ? Color.white.opacity(0.21) : .white)
                                    .shadow(color: .black.opacity(0.16), radius: 1.5, y: 1)
                                pill.strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.08))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).contentShape(.focusEffect, pill)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(scheme == .dark ? 0.08 : 0.07),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

// State is readable from the word, knob position and colour alike.
private struct PowerSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        return Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? Color(red: 0.08, green: 0.50, blue: 0.30) : .black.opacity(0.38))
                Capsule().stroke(.white.opacity(0.55), lineWidth: 1)
                Text(on ? "开" : "关").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38).frame(maxWidth: .infinity, alignment: on ? .leading : .trailing)
                Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 30, height: 30).padding(4)
            }
            .frame(width: 72, height: 38).contentShape(Capsule())
        }
        .buttonStyle(.plain).contentShape(.focusEffect, Capsule())
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct KeyCap: View {
    let text: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    init(_ text: String, size: CGFloat = 11.5) { self.text = text; self.size = size }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.42, style: .continuous)
        Text(text).font(.system(size: size, weight: .semibold, design: .rounded)).foregroundStyle(.primary)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, size * 0.55).frame(minWidth: size * 1.9, minHeight: size * 1.85)
            .background(scheme == .dark ? Color(white: 0.27) : .white, in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.20)))
            .background(shape.fill(.primary.opacity(0.22)).offset(y: 1.5))
    }
}

// The mouse from the app icon, optionally with its right button lit.
private struct MouseGlyph: View {
    let rightButton: Bool
    var body: some View {
        Canvas { context, size in
            let frame = CGRect(origin: .zero, size: size).insetBy(dx: 1.25, dy: 1.25)
            let outline = Path(roundedRect: frame, cornerRadius: frame.width / 2, style: .continuous)
            if rightButton {
                var half = context
                half.clip(to: outline)
                half.fill(Path(CGRect(x: frame.midX, y: 0, width: size.width / 2, height: size.height * 0.45)),
                          with: .foreground)
                var split = Path()
                split.move(to: CGPoint(x: 0, y: size.height * 0.45))
                split.addLine(to: CGPoint(x: size.width, y: size.height * 0.45))
                split.move(to: CGPoint(x: frame.midX, y: 0))
                split.addLine(to: CGPoint(x: frame.midX, y: size.height * 0.45))
                half.stroke(split, with: .foreground, lineWidth: 1.5)
            } else {
                context.fill(Path(roundedRect: CGRect(x: frame.midX - 1.75, y: size.height * 0.19, width: 3.5, height: 9),
                                  cornerRadius: 1.75), with: .foreground)
            }
            context.stroke(outline, with: .foreground, lineWidth: 2.5)
        }
    }
}
