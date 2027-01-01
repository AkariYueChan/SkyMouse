import AppKit
import Carbon.HIToolbox

@main
struct StartupTests {
    static func event(_ reason: OSType?, id: AEEventID = kAEOpenApplication) -> NSAppleEventDescriptor {
        let value = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: id,
                                          targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                          transactionID: AETransactionID(kAnyTransactionID))
        if let reason {
            value.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData)
        }
        return value
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let window = SettingsWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 120),
                                    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.configureClose()
        var requests = 0
        window.quit = { requests += 1 }
        precondition(window.delegate === window && window.standardWindowButton(.closeButton)?.toolTip != nil)
        window.background()
        precondition(requests == 0 && !window.isVisible)
        precondition(window.windowShouldClose(NSPanel()) && requests == 0)
        window.performClose(nil)
        precondition(requests == 1)
        print("AppKit 主窗口关闭触发一次退出，后台收起和辅助窗口关闭均不退出。")
        precondition(LaunchPolicy.background(event(keyAELaunchedAsLogInItem)))
        precondition(LaunchPolicy.background(event(keyAELaunchedAsServiceItem)))
        precondition(!LaunchPolicy.background(nil))
        precondition(!LaunchPolicy.background(event(nil)))
        precondition(!LaunchPolicy.background(event(keyAELaunchedAsLogInItem, id: kAEReopenApplication)))
        precondition(!LaunchPolicy.background(event(42)))
        for enabled in [true, false] {
            for visible in [true, false] {
                var p = LaunchPolicy()
                let show = enabled && !visible
                precondition(!p.visit(-1, enabled: enabled, visible: visible))
                precondition(p.visit(1, enabled: enabled, visible: visible) == show)
                for _ in 0..<100 {
                    precondition(!p.visit(1, enabled: true, visible: false))
                }
                precondition(!p.ended(2))
                precondition(p.ended(1) == show)
                precondition(p.visit(1, enabled: true, visible: false))
                p.manual()
                precondition(!p.ended(1))
                precondition(p.visit(3, enabled: true, visible: false))
                precondition(!p.ended(1))
                precondition(p.ended(3) && p.seen.isEmpty)
            }
        }
        precondition((2...3).contains(LaunchPolicy.displayDuration))
        let interactions: [NSEvent.EventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        let passive: [NSEvent.EventType] = [.appKitDefined, .applicationDefined, .mouseEntered, .mouseMoved, .flagsChanged]
        for type in interactions + passive {
            var p = LaunchPolicy()
            precondition(p.visit(42, enabled: true, visible: false))
            let ticket = p.automatic!
            p.input(type)
            precondition(p.dismiss(ticket, authorized: true) == passive.contains(type))
            precondition(!p.dismiss(ticket, authorized: true))
            precondition(!p.visit(42, enabled: true, visible: false))
        }
        var p = LaunchPolicy()
        precondition(p.visit(42, enabled: true, visible: false))
        let first = p.automatic!
        precondition(!p.dismiss(first, authorized: false))
        precondition(!p.dismiss(first, authorized: true))
        precondition(!p.ended(42))
        precondition(p.visit(42, enabled: true, visible: false))
        let second = p.automatic!
        precondition(p.ended(42))
        precondition(p.visit(42, enabled: true, visible: false))
        let third = p.automatic!
        precondition(!p.dismiss(second, authorized: true))
        precondition(p.dismiss(third, authorized: true))
        p.manual()
        precondition(!p.dismiss(third, authorized: true))
        precondition(!p.ended(42))
        precondition(p.visit(56, enabled: true, visible: false))
        let last = p.automatic!
        p.manual()
        precondition(!p.dismiss(last, authorized: true))
        print("登录、服务、手动与重新打开 6 类启动事件，4 组开关与窗口状态，400 次重复激活和退出重开通过。未更改系统登录项。")
        print("自动收起通过 5 类主动操作和 5 类被动事件检查，保留授权引导，忽略旧进程和手动打开后的延迟回调。")
    }
}
