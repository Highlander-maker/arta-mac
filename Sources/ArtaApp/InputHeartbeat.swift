import AVFoundation
import Foundation

/// "Is audio still arriving?" for the three live input taps (sidebar meter, RTA,
/// loudness). Only one of them runs at a time, so they share one heartbeat. The
/// watchdog in AppModel reads it; `InputHealth` decides what to do about it.
final class InputHeartbeat {
    static let shared = InputHeartbeat()

    /// Monotonic seconds, unaffected by the wall clock being changed.
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    private let lock = NSLock()
    private var lastAudio: Double?
    private var reconfiguredAt: Double?
    private var observer: NSObjectProtocol?

    /// Called from the audio tap.
    func beat() {
        lock.lock()
        lastAudio = Self.now
        lock.unlock()
    }

    func read() -> (lastAudio: Double?, reconfiguredAt: Double?) {
        lock.lock()
        defer { lock.unlock() }
        return (lastAudio, reconfiguredAt)
    }

    /// Call before starting an input engine, so a later reconfiguration of the
    /// device under it is noticed.
    func watch(_ engine: AVAudioEngine) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.reconfiguredAt = Self.now
            self.lock.unlock()
            NSLog("INPUT: configuration change on the input engine")
        }
    }
}
