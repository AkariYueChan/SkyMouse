import AppKit
import CryptoKit
import Darwin

// One user, one controller, including the development build and the installer.
// The kernel frees the lock even on a crash. Never unlink a live lock file.
final class ControllerLease {
    enum Failure: Error { case busy, unavailable }
    private let fd: Int32

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SkyMouse", isDirectory: true)
    }

    init(directory: URL = ControllerLease.directory) throws {
        let path = directory.path
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw Failure.unavailable }
        let dir = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw Failure.unavailable }
        defer { close(dir) }
        var st = stat()
        guard fstat(dir, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o022 == 0 else {
            throw Failure.unavailable
        }
        let file = openat(dir, "controller.lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard file >= 0 else { throw Failure.unavailable }
        guard fstat(file, &st) == 0, st.st_uid == geteuid(), st.st_nlink == 1,
              (st.st_mode & S_IFMT) == S_IFREG, st.st_mode & 0o077 == 0 else {
            close(file)
            throw Failure.unavailable
        }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let failure: Failure = errno == EWOULDBLOCK ? .busy : .unavailable
            close(file)
            throw failure
        }
        fd = file
    }
    deinit { close(fd) }
}

struct ReleaseIdentity: Codable, Equatable {
    static let production = "local.skymouse.scrollbridge"
    static let identifiers = [production, production + ".dev"]
    static let helperName = "Contents/Helpers/SkyMouseRelaunch"
    static let resumeFlag = "--skymouse-resume"
    static let current = read(Bundle.main.bundleURL)

    let path: String
    let identifier: String
    let version: String
    let build: String
    let seal: String
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var helper: URL { url.appendingPathComponent(Self.helperName) }
    var label: String { "v\(version) · 构建 \(build)" }

    static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    // Read from disk, not Bundle's cached Info.plist. A file can be replaced
    // while System Settings is in front, even at an unchanged path and version.
    static func metadata(_ dir: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func read(_ dir: URL) -> Self? {
        let root = canonical(dir)
        guard root.pathExtension == "app", let plist = metadata(root),
              let id = plist["CFBundleIdentifier"] as? String, identifiers.contains(id),
              plist["CFBundleExecutable"] as? String == "SkyMouse",
              let version = plist["CFBundleShortVersionString"] as? String,
              let build = plist["CFBundleVersion"] as? String else { return nil }
        var digest = SHA256()
        for item in ["Contents/Info.plist", "Contents/MacOS/SkyMouse", helperName] {
            let file = root.appendingPathComponent(item)
            guard canonical(file).path == file.path,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  item.hasSuffix("plist") || FileManager.default.isExecutableFile(atPath: file.path),
                  let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
            digest.update(data: Data(SHA256.hash(data: data)))
        }
        return Self(path: root.path, identifier: id, version: version, build: build,
                    seal: Data(digest.finalize()).base64EncodedString())
    }

    var ticket: String { (try? JSONEncoder().encode(self))?.base64EncodedString() ?? "" }
    func matches(_ value: String) -> Bool {
        guard let data = Data(base64Encoded: value),
              let identity = try? JSONDecoder().decode(Self.self, from: data) else { return false }
        return self == identity
    }
    func permitsLaunch(_ args: [String]) -> Bool {
        guard let index = args.firstIndex(of: Self.resumeFlag) else { return true }
        return index + 1 < args.count && matches(args[index + 1])
    }

    // Only react to other real installations, not stale paths, aliases or
    // copies in ZIP files. Do not launch, unregister or modify other apps.
    func otherCopies(_ candidates: [URL]) -> [URL] {
        var seen: Set<String> = [path]
        return candidates.compactMap { candidate in
            let other = Self.canonical(candidate)
            guard other.isFileURL, other.pathExtension == "app", seen.insert(other.path).inserted,
                  let meta = Self.metadata(other), meta["CFBundleIdentifier"] as? String == identifier,
                  meta["CFBundleExecutable"] as? String == "SkyMouse",
                  FileManager.default.isExecutableFile(atPath: other.appendingPathComponent("Contents/MacOS/SkyMouse").path)
            else { return nil }
            return other
        }
    }
    var duplicates: [URL] {
        otherCopies(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier))
    }
    static func controllers(except pid: pid_t) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != pid && !$0.isTerminated && identifiers.contains($0.bundleIdentifier ?? "") &&
                $0.executableURL?.lastPathComponent != "SkyMouseRelaunch"
        }
    }

    func configuration() -> NSWorkspace.OpenConfiguration {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = false
        config.allowsRunningApplicationSubstitution = false
        config.addsToRecentItems = false
        config.arguments = [Self.resumeFlag, ticket]
        return config
    }

    func restartTarget(helperPath: URL, ticket: String) -> URL? {
        guard Self.canonical(helperPath).path == helper.path,
              matches(ticket), Self.read(url) == self else { return nil }
        return url
    }
}
