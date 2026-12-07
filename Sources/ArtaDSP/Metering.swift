import Foundation

// Small pieces of meter behaviour, kept free of audio and UI so they can be
// tested with made-up times and levels.

/// Decides when a live input has stopped delivering buffers (not merely gone
/// quiet) and should be restarted.
///
/// AVAudioEngine can stop without saying so, for instance when an interface
/// reconfigures under it, and a meter then holds its last reading as though it
/// were live.
public struct InputHealth {
    public enum Reason: String, Equatable {
        case stalled = "no audio arriving"
        case reconfigured = "the interface reconfigured"
    }

    public enum Action: Equatable {
        case none
        case restart(Reason, attempt: Int)
        /// Said once, after `maxAttempts` restarts brought no audio back.
        case giveUp
    }

    public var stallSeconds: Double
    public var reconfigureSeconds: Double
    public var maxAttempts: Int

    private var attempts = 0
    private var gaveUp = false
    private var startedAt = 0.0

    public init(stallSeconds: Double = 2, reconfigureSeconds: Double = 0.75, maxAttempts: Int = 3) {
        self.stallSeconds = stallSeconds
        self.reconfigureSeconds = reconfigureSeconds
        self.maxAttempts = maxAttempts
    }

    /// The input was started. `byUser` (tab change, device change, sweep done)
    /// earns a fresh set of attempts; the watchdog's own restarts don't.
    public mutating func started(at now: Double, byUser: Bool) {
        startedAt = now
        if byUser {
            attempts = 0
            gaveUp = false
        }
    }

    public mutating func check(now: Double, lastAudio: Double?, reconfiguredAt: Double?) -> Action {
        let reason: Reason?
        // A configuration change only matters if nothing has arrived since it:
        // starting an engine on a chosen device can post one of its own.
        if let r = reconfiguredAt, r > startedAt, (lastAudio ?? 0) <= r, now - r >= reconfigureSeconds {
            reason = .reconfigured
        } else if now - max(lastAudio ?? startedAt, startedAt) >= stallSeconds {
            reason = .stalled
        } else {
            reason = nil
        }

        guard let reason else {
            if let a = lastAudio, a > startedAt {
                attempts = 0
                gaveUp = false
            }
            return .none
        }
        if gaveUp { return .none }
        if attempts >= maxAttempts {
            gaveUp = true
            return .giveUp
        }
        attempts += 1
        startedAt = now
        return .restart(reason, attempt: attempts)
    }
}

/// Flags an input that is running but carrying nothing: the wrong channel, or a
/// muted send.
public struct SilenceDetector {
    public var thresholdDB: Double
    public var afterSeconds: Double
    private var quietSince: Double?

    public init(thresholdDB: Double = -80, afterSeconds: Double = 3) {
        self.thresholdDB = thresholdDB
        self.afterSeconds = afterSeconds
    }

    public mutating func reset() { quietSince = nil }

    /// Returns true once the level has stayed under the threshold long enough.
    public mutating func update(peakDB: Double, now: Double) -> Bool {
        guard peakDB < thresholdDB else {
            quietSince = nil
            return false
        }
        let since = quietSince ?? now
        quietSince = since
        return now - since >= afterSeconds
    }
}

/// Peak-hold marker for a level bar: sits at the peak, then falls steadily.
public struct PeakHold {
    public var holdSeconds: Double
    public var fallDBPerSecond: Double
    private var peak = -Double.infinity
    private var time = 0.0

    public init(holdSeconds: Double = 1.5, fallDBPerSecond: Double = 12) {
        self.holdSeconds = holdSeconds
        self.fallDBPerSecond = fallDBPerSecond
    }

    public mutating func reset() { peak = -.infinity }

    public mutating func push(_ v: Double, at now: Double) {
        guard v.isFinite, v >= value(at: now) else { return }
        peak = v
        time = now
    }

    /// Where the marker sits at `now`; -infinity before anything was pushed.
    public func value(at now: Double) -> Double {
        peak - max(0, now - time - holdSeconds) * fallDBPerSecond
    }
}
