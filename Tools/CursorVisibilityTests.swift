import Foundation

@main
enum CursorVisibilityTests {
    static func main() {
        var cases = 0
        for canConfigure in [false, true] {
            for canHide in [false, true] {
                for visibility: Bool? in [true, false, nil] {
                    var on = false, depth = 0, shows = 0, hides = 0, requests = 0
                    let driver = PointerDriver(background: { enable in
                        if enable { requests += 1 }
                        guard canConfigure else { return false }
                        if !enable { precondition(depth == 0) }
                        on = enable
                        return true
                    }, hide: {
                        precondition(on && depth == 0)
                        hides += 1
                        if canHide { depth += 1 }
                        return canHide
                    }, show: {
                        precondition(on && depth == 1)
                        shows += 1
                        depth -= 1
                        return true
                    }, visible: { visibility })
                    var controller: CursorVisibility? = CursorVisibility(driver: driver)
                    for round in 1...100 {
                        for _ in 0..<160 { controller!.conceal() }
                        let active = canConfigure && canHide
                        precondition(requests == round && hides == (canConfigure ? round : 0))
                        precondition(controller!.ownsHide == active && on == active)
                        precondition(!controller!.diagnostic().isEmpty)
                        if round == 100 { controller = nil }
                        else { controller!.reveal(); controller!.reveal() }
                        precondition(depth == 0 && !on && shows == (active ? round : 0))
                        cases += 1
                    }
                }
            }
        }
        var sequence = [String]()
        let menu = CursorVisibility(driver: PointerDriver(background: { enabled in
            sequence.append(enabled ? "enable" : "disable")
            return true
        }, hide: { sequence.append("hide"); return true }, show: {
            sequence.append("show"); return true
        }, visible: { nil }))
        for i in 0..<256 {
            sequence = []
            menu.conceal()
            let p = i % 2 == 0 ? CGPoint(x: 300, y: 120) : nil
            let timing = menu.openMenu(position: {
                precondition(menu.ownsHide)
                sequence.append("position")
                return p
            }, finish: { destination in
                precondition(!menu.ownsHide && destination == p)
                sequence.append("finish")
            }, release: { sequence.append("release") })
            precondition(sequence == ["enable","hide","position","show","disable","finish","release"])
            precondition(timing.request >= 0 && timing.complete >= timing.request)
        }
        print("菜单安全位置与无落点回退、显示箭头、手势结束和设备释放顺序通过 256 组")
        var calls = [String]()
        var failsShow = true, failsFlag = true
        let retry = CursorVisibility(driver: PointerDriver(background: { on in
            calls.append(on ? "on" : "off")
            if !on && failsFlag { failsFlag = false; return false }
            return true
        }, hide: { calls.append("hide"); return true }, show: {
            calls.append("show")
            if failsShow { failsShow = false; return false }
            return true
        }, visible: { true }))
        retry.conceal()
        retry.reveal()
        precondition(retry.needsRecovery)
        retry.reveal()
        precondition(retry.needsRecovery && !retry.ownsHide)
        retry.reveal()
        precondition(!retry.needsRecovery)
        precondition(calls == ["on", "hide", "show", "show", "off", "off"])
        print("光标隐藏与恢复 \(cases) 次，含不支持、失败、重复输入、退出和回收重试，未调用系统隐藏接口")
    }
}
