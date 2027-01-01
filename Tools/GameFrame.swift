import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

// Change the demand placed on the compositor, not just the number of
// delivered frames that are classified. Keep fast mode while menus are
// open and briefly after interactions. One continuous stream per window.
struct PanelCadence {
    var reduced = true
    var free = false
    private var until = -Double.infinity

    mutating func boost(at now: Double, for duration: Double = 0.85) {
        guard now.isFinite, duration.isFinite, duration > 0 else { return }
        until = max(until, now + duration)
    }
    func rate(at now: Double) -> Int32 {
        reduced && !free && now >= until ? 24 : 60
    }
    mutating func sample(_ cue: MenuCue, at now: Double) {
        if cue.identifiablePanel || cue == .menu { boost(at: now, for: 0.45) }
    }
}

// One reader per foreground session. Cache only the isolated window filter,
// never its pixels. Geometry, ownership and focus are checked on every request.
final class GameFrame {
    struct Stamp {
        let window: PlayWindow
        let created: Double

        static func accepts(_ game: PlayWindow, id: CGWindowID, pid: pid_t, bundle: String?,
                            onScreen: Bool, layer: Int, size: CGSize) -> Bool {
            // Check identity again at capture time. A game patch, resize or
            // relaunch can replace a window between enumeration and capture.
            id != kCGNullWindowID && Int(id) == game.number && pid == game.pid &&
                bundle == PlayWindow.id && onScreen && layer == 0 &&
                abs(size.width - game.rect.width) <= 2 && abs(size.height - game.rect.height) <= 2
        }

        func usable(for w: PlayWindow, now: Double) -> Bool {
            let age = now - created
            return age >= 0 && age < 2 && window.sameWindow(as: w) && window.rect == w.rect
        }
    }

    private struct Source {
        let stamp: Stamp
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
    }
    private var cached: Source?
    private var imageFallback = false
    private var liveOutput: PanelOutput?
    private var stream: SCStream?
    private var cadence = PanelCadence()
    private var liveHeight = 0
    private var currentRate: Int32 = 0
    // A preflight grant does not mean the initial system confirmation has
    // been dismissed. This stays false until startCapture actually succeeds.
    var didStart: Bool { currentRate > 0 && stream != nil && liveOutput?.active == true }
    private var configuring = false
    private var nextUpdate = 0.0
    private var slowCount = 0, fastCount = 0, failures = 0
    private var firstFrame: Double?
    private var retryAfter = Double.infinity
    // A click, an Esc release and a spontaneous close can describe the same
    // frame. Reuse its classification, never the pixel buffer. A second check
    // must see a genuinely newer frame, even if the input queue was delayed.
    struct Evidence {
        let reading: PanelReading
        let stamp: Double

        func matches(after floor: Double, now: Double) -> Bool {
            stamp >= floor && stamp <= now && now - stamp <= 0.050
        }
    }
    private var latest: Evidence?
    private var pending: ((Evidence) -> Void)?
    private var requestID = 0

    func cancelRequest() {
        requestID &+= 1
        pending = nil
    }

    // A window may be temporarily obscured at stream start or the capture
    // server may interrupt it. Snapshots cover the gap. Retry only an
    // explicitly failed stream, never another start already in progress.
    func shouldRetry(at now: Double) -> Bool {
        now >= retryAfter && liveOutput?.active == false
    }

    var summary: String? {
        guard let firstFrame, let latest, latest.stamp - firstFrame > 0.5 else { return nil }
        let avg = Double(slowCount + fastCount - 1) / (latest.stamp - firstFrame)
        return String(format: "上次识别平均 %.1f 帧/秒，低频 %d 帧，快速 %d 帧，调频失败 %d 次。",
                      avg, slowCount, fastCount, failures)
    }

    func setReducedLoad(_ reduced: Bool, now: Double) {
        cadence.reduced = reduced
        adjustRate(at: now)
    }
    func interaction(at now: Double) {
        cadence.boost(at: now)
        adjustRate(at: now)
    }
    func waitingForNextFrame(at now: Double) -> Bool {
        // A single missed low-rate callback should not launch an expensive
        // screenshot. Explicit interactions bypass this passive watchdog.
        guard cadence.rate(at: now) == 24, currentRate == 24, liveOutput?.active == true,
              let latest, now >= latest.stamp else { return false }
        return now - latest.stamp < 0.150
    }

    private func adjustRate(at now: Double) {
        let rate = cadence.rate(at: now)
        guard currentRate != 0, rate != currentRate, !configuring, now >= nextUpdate,
              let live = stream, let output = liveOutput, output.active, liveHeight > 0 else { return }
        configuring = true
        let config = Self.configuration(height: liveHeight, rate: rate)
        // Never mutate a configuration being used by a pending snapshot.
        // A request arriving mid-update is folded into the next decision.
        Task { @MainActor [weak self, weak live] in
            guard let self, let live, self.stream === live, self.liveOutput === output, output.active else { return }
            do {
                try await live.updateConfiguration(config)
                guard self.stream === live, self.liveOutput === output else { return }
                self.currentRate = rate
                self.configuring = false
                self.adjustRate(at: ProcessInfo.processInfo.systemUptime)
            } catch {
                guard self.stream === live, self.liveOutput === output else { return }
                self.configuring = false
                self.failures += 1
                self.nextUpdate = ProcessInfo.processInfo.systemUptime + 2
            }
        }
    }

    func watch(_ w: PlayWindow, free: Bool, reduceLoad: Bool, preparing: Bool = false,
               consume: @escaping (PanelReading, Double) -> Void) {
        stop()
        cadence = PanelCadence()
        cadence.reduced = reduceLoad
        cadence.free = free
        cadence.boost(at: ProcessInfo.processInfo.systemUptime, for: 0.55)
        let output = PanelOutput { [weak self] reading, stamp in
            guard let self, self.latest.map({ stamp > $0.stamp }) ?? true else { return }
            let evidence = Evidence(reading: reading, stamp: stamp)
            self.latest = evidence
            if self.firstFrame == nil { self.firstFrame = stamp }
            if self.currentRate == 24 { self.slowCount += 1 } else { self.fastCount += 1 }
            self.cadence.sample(reading.cue, at: stamp)
            self.adjustRate(at: ProcessInfo.processInfo.systemUptime)
            consume(reading, stamp)
            self.pending?(evidence)
        }
        output.returning(free || preparing)
        liveOutput = output
        retryAfter = ProcessInfo.processInfo.systemUptime + 2
        Task { @MainActor in
            guard output.active, CGPreflightScreenCaptureAccess(),
                  PlayWindow.foreground()?.processIdentifier == w.pid, w.isCurrent(),
                  let source = await source(for: w), output.active,
                  PlayWindow.foreground()?.processIdentifier == w.pid, w.isCurrent() else {
                output.invalidate()
                return
            }
            let rate = cadence.rate(at: ProcessInfo.processInfo.systemUptime)
            let config = Self.configuration(height: source.configuration.height, rate: rate)
            let live = SCStream(filter: source.filter, configuration: config, delegate: output)
            do {
                try live.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                stream = live
                try await live.startCapture()
                guard output.active, stream === live, liveOutput === output else {
                    try? await live.stopCapture()
                    return
                }
                liveHeight = config.height
                currentRate = rate
                adjustRate(at: ProcessInfo.processInfo.systemUptime)
            } catch {
                output.invalidate()
                if stream === live { stream = nil }
                // Single-window snapshots remain available if live output fails.
            }
        }
    }

    func stop() {
        cancelRequest()
        latest = nil
        retryAfter = .infinity
        liveOutput?.invalidate()
        liveOutput = nil
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        cached = nil
        liveHeight = 0
        currentRate = 0
        configuring = false
        nextUpdate = 0
        firstFrame = nil
        slowCount = 0
        fastCount = 0
        failures = 0
    }

    func returning(_ free: Bool) {
        liveOutput?.returning(free)
        let now = ProcessInfo.processInfo.systemUptime
        cadence.free = free
        cadence.boost(at: now, for: 0.45)
        adjustRate(at: now)
    }

    func inspect(_ w: PlayWindow, after floor: Double, interaction: Bool, proactive: Bool, valid: @escaping () -> Bool,
                 completion: @escaping (MenuCue?) -> Void) {
        cancelRequest()
        guard valid() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard liveOutput?.active == true, let latest, now - latest.stamp < 0.105 else {
            snapshot(w, interaction: interaction, proactive: proactive, valid: valid, completion: completion)
            return
        }
        let ticket = requestID
        func use(_ sample: Evidence) {
            completion(interaction || proactive ? sample.reading.cue : sample.reading.returnCue)
        }
        if latest.matches(after: floor, now: now) {
            use(latest)
            return
        }
        pending = { [weak self] sample in
            guard let self, self.requestID == ticket, valid(),
                  sample.matches(after: floor, now: ProcessInfo.processInfo.systemUptime) else { return }
            self.cancelRequest()
            use(sample)
        }
        // If the window stream stalls after a click, keep the old isolated
        // screenshot path available. Old timeouts cannot trigger a new read.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.042) { [weak self] in
            guard let self, self.requestID == ticket, valid() else { return }
            self.cancelRequest()
            self.snapshot(w, interaction: interaction, proactive: proactive, valid: valid, completion: completion)
        }
    }

    private func snapshot(_ w: PlayWindow, interaction: Bool, proactive: Bool, valid: @escaping () -> Bool,
                          completion: @escaping (MenuCue?) -> Void) {
        Task { @MainActor in
            func current() -> Bool {
                valid() && PlayWindow.foreground()?.processIdentifier == w.pid && w.isCurrent()
            }
            guard current(), CGPreflightScreenCaptureAccess(),
                  let source = await source(for: w), current() else {
                completion(nil)
                return
            }
            // A valid BGRA buffer needs no second full-window bitmap or colour
            // conversion. Perform all scanning off the input callback thread.
            if !imageFallback {
                let cue = await readBuffer(source, interaction: interaction, proactive: proactive)
                guard current() else { completion(nil); return }
                if let cue {
                    completion(cue)
                    return
                }
                // Some capture configurations cannot supply CPU-readable BGRA.
                // Fall back to the previous single-window API for this session.
                imageFallback = true
            }
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: source.filter,
                                                                     configuration: source.configuration)
                guard current() else { completion(nil); return }
                let cue = await Task.detached(priority: .userInitiated) {
                    MenuDetector.classify(image, interaction: interaction, proactive: proactive)
                }.value
                completion(current() ? cue : nil)
            } catch {
                if cached?.filter === source.filter { cached = nil }
                completion(nil)
            }
        }
    }

    @MainActor private func readBuffer(_ source: Source, interaction: Bool, proactive: Bool) async -> MenuCue? {
        do {
            let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: source.filter,
                                                                          configuration: source.configuration)
            guard CMSampleBufferIsValid(sample), CMSampleBufferDataIsReady(sample),
                  let buffer = CMSampleBufferGetImageBuffer(sample) else { return nil }
            return await Task.detached(priority: .userInitiated) {
                MenuDetector.classify(buffer, interaction: interaction, proactive: proactive)
            }.value
        } catch {
            return nil
        }
    }

    private static func configuration(height: Int, rate: Int32) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = 900
        config.height = height
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        config.capturesAudio = false
        // Sonoma has neither microphone capture nor HDR/click rendering controls.
        if #available(macOS 15.0, *) {
            config.captureDynamicRange = .SDR
            config.showMouseClicks = false
            config.captureMicrophone = false
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: rate)
        config.queueDepth = 3
        return config
    }

    @MainActor private func source(for w: PlayWindow) async -> Source? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached, cached.stamp.usable(for: w, now: now) { return cached }
        cached = nil
        guard let id = CGWindowID(exactly: w.number), id != kCGNullWindowID else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  let owner = window.owningApplication,
                  Stamp.accepts(w, id: window.windowID, pid: owner.processID, bundle: owner.bundleIdentifier,
                                onScreen: window.isOnScreen, layer: Int(window.windowLayer), size: window.frame.size),
                  PlayWindow.foreground()?.processIdentifier == w.pid else { return nil }

            // 始终使用单窗口过滤器，找不到游戏时不回退到显示器截图。
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = window.frame.size
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
                  let height = Int(exactly: (900 * size.height / size.width).rounded()),
                  (180...4096).contains(height) else { return nil }
            let config = Self.configuration(height: height, rate: 60)
            let result = Source(stamp: Stamp(window: w, created: now), filter: filter, configuration: config)
            cached = result
            return result
        } catch {
            return nil
        }
    }
}
