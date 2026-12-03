import Foundation

// MARK: - Biquad

/// One second-order IIR section, normalised so a0 = 1.
///
/// Double precision on purpose: the K-weighting high-pass has its poles at
/// |z| ≈ 0.995, where Float rounding visibly moves a 38 Hz corner and lets the
/// state drift over a long show.
public struct Biquad: Equatable, Sendable {
    public var b0: Double, b1: Double, b2: Double
    public var a1: Double, a2: Double

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// |H(e^jω)| at frequency `f`.
    public func magnitude(atFrequency f: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * f / sampleRate
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        return sqrt((nr * nr + ni * ni) / (dr * dr + di * di))
    }

    /// Bilinear transform (no pre-warp) of the analog section
    /// (n2·s² + n1·s + n0) / (d2·s² + d1·s + d0).
    public static func bilinear(num: (Double, Double, Double), den: (Double, Double, Double),
                                sampleRate: Double) -> Biquad {
        let k = 2 * sampleRate
        func map(_ p: (Double, Double, Double)) -> (Double, Double, Double) {
            let (q2, q1, q0) = p
            return (q2 * k * k + q1 * k + q0, -2 * q2 * k * k + 2 * q0, q2 * k * k - q1 * k + q0)
        }
        let n = map(num), d = map(den)
        return Biquad(b0: n.0 / d.0, b1: n.1 / d.0, b2: n.2 / d.0, a1: d.1 / d.0, a2: d.2 / d.0)
    }

    /// Product of several sections' magnitudes at `f`.
    public static func cascadeMagnitude(_ sections: [Biquad], atFrequency f: Double,
                                        sampleRate: Double) -> Double {
        sections.reduce(1.0) { $0 * $1.magnitude(atFrequency: f, sampleRate: sampleRate) }
    }
}

/// Transposed direct form II state for one `Biquad`.
struct BiquadState {
    var z1 = 0.0, z2 = 0.0

    @inline(__always)
    mutating func process(_ x: Double, _ c: Biquad) -> Double {
        let y = c.b0 * x + z1
        z1 = c.b1 * x - c.a1 * y + z2
        z2 = c.b2 * x - c.a2 * y
        return y
    }

    /// Long silences leave the state decaying through denormals, which are slow
    /// on Intel. Called once per processed chunk, not per sample.
    mutating func flushDenormals() {
        if abs(z1) < 1e-30 { z1 = 0 }
        if abs(z2) < 1e-30 { z2 = 0 }
    }
}

// MARK: - K-weighting

/// ITU-R BS.1770-4 K-weighting: a high-shelf ("stage 1", head effects) followed
/// by the RLB high-pass ("stage 2").
///
/// The standard only tabulates 48 kHz coefficients. These are derived from the
/// underlying analog-style parameters for any rate (the same derivation
/// libebur128 uses); at 48 kHz they reproduce the BS.1770 table to ~1e-14,
/// which `LoudnessTests` checks.
public enum KWeighting {
    public static func shelf(sampleRate fs: Double) -> Biquad {
        let f0 = 1681.974450955533, gainDB = 3.999843853973347, q = 0.7071752369554196
        let k = tan(Double.pi * f0 / fs)
        let vh = pow(10, gainDB / 20)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: (vh + vb * k / q + k * k) / a0,
                      b1: 2 * (k * k - vh) / a0,
                      b2: (vh - vb * k / q + k * k) / a0,
                      a1: 2 * (k * k - 1) / a0,
                      a2: (1 - k / q + k * k) / a0)
    }

    /// Numerator stays [1, −2, 1], un-normalised, exactly as in the standard;
    /// the −0.691 dB constant in the loudness formula accounts for it.
    public static func highPass(sampleRate fs: Double) -> Biquad {
        let f0 = 38.13547087602444, q = 0.5003270373238773
        let k = tan(Double.pi * f0 / fs)
        let d = 1 + k / q + k * k
        return Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / d, a2: (1 - k / q + k * k) / d)
    }
}

// MARK: - Loudness meter

/// EBU R 128 / ITU-R BS.1770-4 loudness meter: Momentary (400 ms), Short-term
/// (3 s), gated Integrated, Loudness Range (EBU Tech 3342) and True Peak.
///
/// Pure state machine like the rest of ArtaDSP: the caller owns capture and
/// hands over blocks of samples. Everything advances in 100 ms steps, so M and
/// S refresh at 10 Hz and the integration gating blocks overlap by 75%, as the
/// standard specifies.
///
/// Mono feeds: give one channel with weight 2.0 ("dual mono") to read the same
/// as that signal on both legs of a stereo pair. With weight 1.0 it reads 3 dB
/// lower. BS.1770 itself only defines the multichannel sum.
public final class LoudnessMeter {
    public static let absoluteGateLUFS = -70.0
    public static let integratedRelativeGateLU = -10.0
    public static let rangeRelativeGateLU = -20.0

    public let sampleRate: Double
    public let channelWeights: [Double]
    /// Samples per 100 ms step.
    public let stepSamples: Int

    /// Whether completed blocks count towards Integrated, LRA and the maxima.
    /// Momentary and Short-term keep running while paused.
    public var isIntegrating = true

    public private(set) var maxMomentary = -Double.infinity
    public private(set) var maxShortTerm = -Double.infinity
    /// Seconds of audio that have counted towards Integrated since the last reset.
    public private(set) var integratedSeconds = 0.0

    private let shelf: Biquad
    private let highPass: Biquad
    private var shelfState: [BiquadState]
    private var highPassState: [BiquadState]
    private var stepSums: [Double]
    private var stepFill = 0

    private static let historySteps = 30
    private var history: [Double]
    private var historyIndex = 0
    private var stepsSeen = 0

    private var gatingBlocks: [Double] = []
    private var shortTermBlocks: [Double] = []
    private let truePeak: [TruePeakDetector]?

    /// Returns nil for an empty channel list or a sample rate too low to hold a
    /// 100 ms step.
    public init?(sampleRate: Double, channelWeights: [Double], measureTruePeak: Bool = true) {
        let step = Int((sampleRate * 0.1).rounded())
        guard !channelWeights.isEmpty, step > 0, sampleRate >= 8000 else { return nil }
        self.sampleRate = sampleRate
        self.channelWeights = channelWeights
        self.stepSamples = step
        shelf = KWeighting.shelf(sampleRate: sampleRate)
        highPass = KWeighting.highPass(sampleRate: sampleRate)
        shelfState = Array(repeating: BiquadState(), count: channelWeights.count)
        highPassState = shelfState
        stepSums = Array(repeating: 0, count: channelWeights.count)
        history = Array(repeating: 0, count: Self.historySteps)
        truePeak = measureTruePeak ? channelWeights.map { _ in TruePeakDetector() } : nil
    }

    public var channelCount: Int { channelWeights.count }

    // MARK: Feeding

    /// One array per channel, same order and count as `channelWeights`, all the
    /// same length.
    public func process(_ channels: [[Float]]) {
        precondition(channels.count == channelCount, "channel count mismatch")
        let frames = channels.map(\.count).min() ?? 0
        guard frames > 0 else { return }
        var pointers: [UnsafePointer<Float>] = []
        func withAll(_ i: Int, _ body: () -> Void) {
            if i == channels.count { body(); return }
            channels[i].withUnsafeBufferPointer { buf in
                pointers.append(buf.baseAddress!)
                withAll(i + 1, body)
            }
        }
        withAll(0) { process(channels: pointers, frameCount: frames) }
    }

    /// Non-interleaved pointers, one per channel, each valid for `frameCount`.
    public func process(channels: [UnsafePointer<Float>], frameCount: Int) {
        precondition(channels.count == channelCount, "channel count mismatch")
        var offset = 0
        while offset < frameCount {
            let n = min(frameCount - offset, stepSamples - stepFill)
            for c in 0..<channelCount {
                let x = channels[c]
                var s1 = shelfState[c], s2 = highPassState[c]
                var acc = 0.0
                for i in offset..<(offset + n) {
                    let y = s2.process(s1.process(Double(x[i]), shelf), highPass)
                    acc += y * y
                }
                s1.flushDenormals(); s2.flushDenormals()
                shelfState[c] = s1; highPassState[c] = s2
                stepSums[c] += acc
                truePeak?[c].process(x + offset, count: n, track: isIntegrating)
            }
            stepFill += n
            offset += n
            if stepFill == stepSamples { completeStep() }
        }
    }

    private func completeStep() {
        var energy = 0.0
        for c in 0..<channelCount {
            energy += channelWeights[c] * stepSums[c] / Double(stepSamples)
            stepSums[c] = 0
        }
        stepFill = 0
        history[historyIndex] = energy
        historyIndex = (historyIndex + 1) % Self.historySteps
        stepsSeen += 1

        guard isIntegrating else { return }
        if let m = momentaryEnergy {
            gatingBlocks.append(m)
            maxMomentary = max(maxMomentary, Self.lufs(m))
        }
        if let s = shortTermEnergy {
            shortTermBlocks.append(s)
            maxShortTerm = max(maxShortTerm, Self.lufs(s))
        }
        integratedSeconds += Double(stepSamples) / sampleRate
    }

    // MARK: Readings (LUFS; nil = not enough audio yet, or everything gated out)

    /// Momentary loudness: last 400 ms. Nil until 400 ms has been seen.
    public var momentary: Double? { momentaryEnergy.map(Self.lufs) }

    /// Short-term loudness: last 3 s. Nil until 3 s has been seen.
    public var shortTerm: Double? { shortTermEnergy.map(Self.lufs) }

    /// Gated integrated loudness since the last reset (absolute −70 LUFS gate,
    /// then relative −10 LU gate). Nil while nothing has passed the gates.
    public var integrated: Double? {
        Self.gatedMean(gatingBlocks, relativeGateLU: Self.integratedRelativeGateLU).map(Self.lufs)
    }

    /// EBU Tech 3342 Loudness Range in LU: spread between the 10th and 95th
    /// percentiles of short-term loudness, after an absolute −70 LUFS gate and a
    /// relative −20 LU gate. Nil until there are enough short-term values.
    public var loudnessRange: Double? { Self.loudnessRange(shortTermEnergies: shortTermBlocks) }

    /// Tech 3342 LRA from a list of short-term energies (mean squares, not LUFS).
    static func loudnessRange(shortTermEnergies: [Double]) -> Double? {
        let absT = energy(absoluteGateLUFS)
        let above = shortTermEnergies.filter { $0 > absT }
        guard !above.isEmpty else { return nil }
        let mean = above.reduce(0, +) / Double(above.count)
        let relT = mean * pow(10, rangeRelativeGateLU / 10)
        let kept = above.filter { $0 > relT }.map(lufs).sorted()
        guard kept.count >= 2 else { return nil }
        func percentile(_ p: Double) -> Double {
            kept[Int((Double(kept.count - 1) * p).rounded())]
        }
        return percentile(0.95) - percentile(0.10)
    }

    /// Highest true peak per channel since the last reset, dBTP. Nil when true
    /// peak isn't measured.
    public var truePeakDBTP: [Double]? { truePeak?.map(\.maxDBTP) }

    /// Highest true peak per channel in the most recent processed chunk, dBTP —
    /// for a live peak bar rather than the held maximum.
    public var recentTruePeakDBTP: [Double]? { truePeak?.map(\.recentDBTP) }

    private var momentaryEnergy: Double? { meanOfLast(4) }
    private var shortTermEnergy: Double? { meanOfLast(Self.historySteps) }

    private func meanOfLast(_ n: Int) -> Double? {
        guard stepsSeen >= n else { return nil }
        var sum = 0.0
        for k in 1...n {
            sum += history[(historyIndex - k + Self.historySteps) % Self.historySteps]
        }
        return sum / Double(n)
    }

    // MARK: Resetting

    /// Start a new Integrated / LRA / max / true-peak measurement. Momentary and
    /// Short-term carry on from the audio already seen.
    public func resetIntegration() {
        gatingBlocks.removeAll(keepingCapacity: true)
        shortTermBlocks.removeAll(keepingCapacity: true)
        maxMomentary = -.infinity
        maxShortTerm = -.infinity
        integratedSeconds = 0
        truePeak?.forEach { $0.reset() }
    }

    /// Everything back to power-on state, filters included.
    public func reset() {
        resetIntegration()
        for c in 0..<channelCount {
            shelfState[c] = BiquadState(); highPassState[c] = BiquadState(); stepSums[c] = 0
        }
        stepFill = 0
        history = Array(repeating: 0, count: Self.historySteps)
        historyIndex = 0
        stepsSeen = 0
    }

    // MARK: Helpers

    public static func lufs(_ energy: Double) -> Double {
        energy > 0 ? -0.691 + 10 * log10(energy) : -.infinity
    }

    static func energy(_ lufs: Double) -> Double { pow(10, (lufs + 0.691) / 10) }

    static func gatedMean(_ blocks: [Double], relativeGateLU: Double) -> Double? {
        let absT = energy(absoluteGateLUFS)
        var sum = 0.0, n = 0
        for e in blocks where e > absT { sum += e; n += 1 }
        guard n > 0 else { return nil }
        let relT = sum / Double(n) * pow(10, relativeGateLU / 10)
        sum = 0; n = 0
        for e in blocks where e > absT && e > relT { sum += e; n += 1 }
        return n > 0 ? sum / Double(n) : nil
    }
}

// MARK: - True peak

/// 4× oversampled peak detector (BS.1770-4 Annex 2 approach): a polyphase
/// windowed-sinc interpolator finds peaks that fall between samples.
///
/// Phase 0 of the interpolator is a pure delay of the input, so the true peak is
/// never below the sample peak. Accuracy is checked in `LoudnessTests` against
/// sines whose real peak is known analytically.
public final class TruePeakDetector {
    public static let factor = 4
    /// Taps per phase. Total filter length 4 × 12 + 1 = 49, as in the standard's
    /// example filter (48 taps), centred so phase 0 hits the input samples.
    static let tapsPerPhase = 13
    /// Phase-major: taps of phase p at [p * tapsPerPhase ..< (p + 1) * tapsPerPhase].
    static let flatPhases: [Double] = design().flatMap { $0 }

    private var buffer: [Double]
    private var position = 0
    public private(set) var maxAbs = 0.0
    public private(set) var recentAbs = 0.0

    public init() {
        buffer = Array(repeating: 0, count: 2 * Self.tapsPerPhase)
    }

    public var maxDBTP: Double { maxAbs > 0 ? 20 * log10(maxAbs) : -.infinity }
    public var recentDBTP: Double { recentAbs > 0 ? 20 * log10(recentAbs) : -.infinity }

    public func reset() {
        maxAbs = 0
        recentAbs = 0
    }

    /// `track`: whether this chunk may raise the held maximum (false while the
    /// meter is paused). `recentAbs` always reflects this chunk.
    public func process(_ x: UnsafePointer<Float>, count: Int, track: Bool = true) {
        let t = Self.tapsPerPhase
        let l = Self.factor
        var peak = 0.0
        var pos = position
        Self.flatPhases.withUnsafeBufferPointer { h in
            buffer.withUnsafeMutableBufferPointer { buf in
                for i in 0..<count {
                    let v = Double(x[i])
                    // Mirror-write so the newest `t` samples are always contiguous:
                    // buf[pos + t - k] is x[n - k] for k = 0..<t.
                    pos = (pos + 1) % t
                    buf[pos] = v
                    buf[pos + t] = v
                    for p in 0..<l {
                        var acc = 0.0
                        for k in 0..<t { acc += h[p * t + k] * buf[pos + t - k] }
                        peak = max(peak, abs(acc))
                    }
                }
            }
        }
        position = pos
        recentAbs = peak
        if track { maxAbs = max(maxAbs, peak) }
    }

    private static func design() -> [[Double]] {
        let l = factor
        let n = l * (tapsPerPhase - 1) + 1          // 49
        let centre = Double(n - 1) / 2              // 24 → phase 0, tap 6
        let beta = 7.0
        func i0(_ x: Double) -> Double {             // modified Bessel, first kind, order 0
            var sum = 1.0, term = 1.0
            for k in 1..<40 {
                term *= (x / (2 * Double(k))) * (x / (2 * Double(k)))
                sum += term
                if term < 1e-14 * sum { break }
            }
            return sum
        }
        var taps = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let x = (Double(i) - centre) / Double(l)
            let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            let r = (Double(i) - centre) / centre
            let w = i0(beta * sqrt(max(0, 1 - r * r))) / i0(beta)
            taps[i] = sinc * w
        }
        // Polyphase split; each phase normalised to unity DC gain.
        return (0..<l).map { p in
            var phase = [Double](repeating: 0, count: tapsPerPhase)
            var k = 0
            var i = p
            while i < n { phase[k] = taps[i]; k += 1; i += l }
            let sum = phase.reduce(0, +)
            return phase.map { $0 / sum }
        }
    }
}
