import AppKit
import Darwin

@main
enum ReleaseGuardTests {
    static func testLease(in dir: URL) throws {
        let lock = dir.appendingPathComponent("instance")
        let file = lock.appendingPathComponent("controller.lock")
        let child = Process()
        let signal = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--hold", lock.path]
        child.standardOutput = signal
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        precondition(signal.fileHandleForReading.readData(ofLength: 1) == Data([1]))
        for _ in 0..<100 {
            do { _ = try ControllerLease(directory: lock); preconditionFailure("unexpected second owner") }
            catch ControllerLease.Failure.busy {}
        }
        let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as! NSNumber
        child.terminate()
        child.waitUntilExit()
        for _ in 0..<100 { _ = try ControllerLease(directory: lock) }
        let next = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as! NSNumber
        precondition(inode == next)
        let link = dir.appendingPathComponent("symlink")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: lock)
        do { _ = try ControllerLease(directory: link); preconditionFailure() }
        catch ControllerLease.Failure.unavailable {}
        let alias = dir.appendingPathComponent("link")
        try FileManager.default.linkItem(at: file, to: alias)
        do { _ = try ControllerLease(directory: lock); preconditionFailure() }
        catch ControllerLease.Failure.unavailable {}
        print("独立进程持锁时 100 次竞争全部拒绝，进程退出后同一文件重新获取 100 次，拒绝符号链接和硬链接")
    }

    static func testIdentity(in dir: URL) throws {
        let fm = FileManager.default
        let base = dir.appendingPathComponent("带 空格/原版.app", isDirectory: true)
        let copy = dir.appendingPathComponent("副本.app", isDirectory: true)
        let alias = dir.appendingPathComponent("别名.app", isDirectory: true)
        let exe = base.appendingPathComponent("Contents/MacOS/SkyMouse")
        let helper = base.appendingPathComponent(ReleaseIdentity.helperName)
        for file in [exe,helper] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        func info(_ app: URL, _ version: String, _ build: String, _ id: String) throws {
            let plist = ["CFBundleShortVersionString":version, "CFBundleVersion":build,
                         "CFBundleIdentifier":id,"CFBundleExecutable":"SkyMouse"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
        }
        let id = ReleaseIdentity.production
        try info(base,"1.3","13.0",id)
        let release = ReleaseIdentity.read(base)!
        let valid = release.ticket
        precondition(!valid.isEmpty && release.matches(valid))
        precondition(release.permitsLaunch(["SkyMouse"]))
        precondition(!release.permitsLaunch(["SkyMouse",ReleaseIdentity.resumeFlag]))
        precondition(!release.permitsLaunch(["SkyMouse",ReleaseIdentity.resumeFlag,"?"]))
        let config = release.configuration()
        precondition(!config.allowsRunningApplicationSubstitution && !config.createsNewApplicationInstance)
        precondition(release.permitsLaunch(config.arguments))
        precondition(release.restartTarget(helperPath: helper, ticket: valid)?.path == base.path)
        try fm.createSymbolicLink(at: alias, withDestinationURL: base)
        precondition(release.otherCopies([base,alias,copy]).isEmpty)
        try fm.copyItem(at: base, to: copy)
        let other = ReleaseIdentity.read(copy)!
        precondition(!other.matches(valid) && !other.permitsLaunch(config.arguments))
        precondition(release.restartTarget(helperPath: other.helper, ticket: valid) == nil)
        precondition(release.otherCopies([base,alias,copy,copy]).map(\.path) == [copy.path])
        try info(copy,"1.3","13.0",id + ".dev")
        precondition(release.otherCopies([copy]).isEmpty)
        for (v,b,i) in [("0.9","9.2",id),("1.3","13.1",id),("1.3","13.0",id + ".dev")] {
            try info(base,v,b,i)
            precondition(release.restartTarget(helperPath: helper,ticket:valid) == nil)
        }
        try info(base,"1.3","13.0",id)
        for f in [exe,helper] {
            try Data("different".utf8).write(to: f)
            precondition(release.restartTarget(helperPath: helper,ticket:valid) == nil)
            try Data("fixture".utf8).write(to: f)
        }
        precondition(release.restartTarget(helperPath: helper,ticket:valid) != nil)
        try fm.removeItem(at: helper)
        precondition(release.restartTarget(helperPath: helper,ticket:valid) == nil)
        print("旧版、同版不同构建、同名副本、替换主程序或助手、路径别名、助手缺失与精确重启参数检查通过")
    }

    static func main() throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "--hold" {
            let lease = try ControllerLease(directory: URL(fileURLWithPath: args[2]))
            withExtendedLifetime(lease) {
                FileHandle.standardOutput.write(Data([1]))
                sleep(15)
            }
            return
        }
        let dir = URL(fileURLWithPath: ".build/guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try testLease(in: dir)
        try testIdentity(in: dir)
    }
}
