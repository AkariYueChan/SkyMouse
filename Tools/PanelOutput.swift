import Foundation
import CoreMedia
import ScreenCaptureKit

// Exactly one serial screen output. Audio and microphone are both disabled.
// Process the surface on the capture queue and send just the cue to the main
// loop. Stopping the session invalidates callbacks already waiting in either.
final class PanelOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "local.skymouse.panel", qos: .userInitiated)
    private let lock = NSLock()
    private var stopped = false
    private var cursorFree = false
    private var previous = -Double.infinity
    private let consume: (PanelReading, Double) -> Void
    private let secondsPerTick: Double

    init(consume: @escaping (PanelReading, Double) -> Void) {
        self.consume = consume
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        secondsPerTick = Double(base.numer) / Double(base.denom) / 1e9
        super.init()
    }
    var active: Bool { lock.withLock { !stopped } }
    func invalidate() { lock.withLock { stopped = true } }
    func returning(_ free: Bool) { lock.withLock { cursorFree = free } }
    func stream(_ stream: SCStream, didStopWithError error: Error) { invalidate() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard active, type == .screen, sample.isValid, CMSampleBufferDataIsReady(sample),
              let rows = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let metadata = rows.first,
              let raw = metadata[.status] as? Int, let status = SCFrameStatus(rawValue: raw),
              status == .complete || status == .started,
              let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let received = ProcessInfo.processInfo.systemUptime
        var stamp = received
        if let display = (metadata[.displayTime] as? NSNumber)?.uint64Value, display > 0 {
            let absolute = mach_absolute_time()
            if absolute >= display {
                let age = Double(absolute - display) * secondsPerTick
                guard age <= 0.095 else { return }
                stamp -= age
            }
        }
        // Throttle capture at the source. A second 14 ms gate here can drop
        // every other frame when two callbacks arrive slightly out of phase.
        guard stamp - previous >= 0.006 else { return }
        previous = stamp
        let checkReturn = lock.withLock { cursorFree }
        guard let reading = MenuDetector.read(buffer, strict: true, checkReturn: checkReturn), active else { return }
        let time = stamp
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.consume(reading, time)
        }
    }
}
