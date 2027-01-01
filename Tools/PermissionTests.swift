import Foundation

// Pure snapshots only. These checks do not request permissions or open Settings.
@main
struct PermissionTests {
    private static let order: [SetupPermission] = [.accessibility, .input, .screen]

    private static func snapshot(_ bits: Int) -> SetupAccess {
        SetupAccess(trusted: bits & 1 != 0, posting: bits & 1 != 0, input: bits & 2 != 0, screen: bits & 4 != 0)
    }

    static func main() {
        let panes = ["Privacy_Accessibility", "Privacy_ListenEvent", "Privacy_ScreenCapture"]
        precondition(SetupPermission.allCases == order)
        precondition(Set(order.map(\.title)).count == order.count)
        for (permission, pane) in zip(order, panes) {
            precondition(!permission.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            precondition(permission.pane == pane)
            precondition(permission.settingsURLs(on: PrivacySystem(major: 14, minor: 0)).first?.absoluteString ==
                "x-apple.systempreferences:com.apple.preference.security?" + pane)
        }

        // Include unchanged and multi-bit updates on return from Settings.
        for bits in 0...7 {
            let access = snapshot(bits)
            precondition(access.count == bits.nonzeroBitCount)
            precondition(access.ready == (bits == 7))
            let missing = order.indices.first { bits & (1 << $0) == 0 }
            precondition(access.firstMissing == missing.map { order[$0] })
            for (index, permission) in order.enumerated() {
                precondition(access.granted(permission) == (bits & (1 << index) != 0))
            }
            for next in 0...7 {
                precondition((access == snapshot(next)) == (bits == next))
            }
        }

        let orders = [[1, 2, 4], [1, 4, 2], [2, 1, 4], [2, 4, 1], [4, 1, 2], [4, 2, 1]]
        for grant in orders {
            for revoke in orders {
                var bits = 0
                for (index, bit) in grant.enumerated() {
                    bits |= bit
                    precondition(snapshot(bits).ready == (index == 2))
                }
                for (index, bit) in revoke.enumerated() {
                    bits &= ~bit
                    let access = snapshot(bits)
                    precondition(!access.ready && access.count == 2 - index)
                    precondition(access.firstMissing != nil)
                    // Granting just the most recently revoked permission only
                    // restores access when the other two are still present.
                    precondition(snapshot(bits | bit).ready == (index == 0))
                }
            }
        }
        let systems = [(14, 0, "辅助功能"), (14, 7, "辅助功能"), (15, 0, "辅助功能"),
                       (26, 7, "辅助功能"), (27, 0, "设备控制和数据访问"),
                       (27, 2, "设备控制和数据访问"), (27, 3, "系统与 App 保护覆盖"),
                       (27, 10, "系统与 App 保护覆盖")]
        for (major, minor, expectedTitle) in systems {
            let system = PrivacySystem(major: major, minor: minor)
            precondition(system.controlTitle == expectedTitle)
            let scoped = major == 27 && minor >= 3
            precondition(system.usesAppScope == scoped)
            for (step, pane) in zip(order, panes) {
                let urls = step.settingsURLs(on: system)
                precondition(urls.first?.query == pane && urls.last?.query == nil)
                precondition(urls.first?.absoluteString.hasPrefix(system.settingsRoot) == true)
                precondition(urls.allSatisfy { $0.scheme == "x-apple.systempreferences" })
                precondition(Set(urls).count == urls.count)
                if major == 27 { precondition(urls[1].absoluteString.contains("preference.security?")) }
                let normal = step.instructions(on: system, limited: false).joined()
                let restricted = step.instructions(on: system, limited: true).joined()
                precondition((normal != restricted) == (step == .accessibility && scoped))
                precondition(!normal.isEmpty && !step.purpose.isEmpty)
                if step == .screen { precondition(normal.contains("仅系统录音")) }
                if step == .screen || step == .input {
                    precondition(normal.contains("稍后") && normal.contains("重启此版本"))
                    precondition(!normal.contains("请选择它"))
                }
            }
        }
        for bits in 0..<16 {
            let state = SetupAccess(trusted: bits & 1 != 0, posting: bits & 2 != 0,
                                    input: bits & 4 != 0, screen: bits & 8 != 0)
            precondition(state.ready == (bits == 15))
            precondition(state.limited == (bits & 3 == 1))
            precondition(state.granted(.accessibility) == (bits & 3 == 3))
            if bits & 3 != 3 { precondition(state.firstMissing == .accessibility) }
        }
        print("权限引导通过 8 个系统版本、16 种能力组合、64 组状态比较与 36 组授权撤销顺序检查")
    }
}
