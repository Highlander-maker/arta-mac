import Foundation

// MARK: - Time-domain A / C weighting

extension BandFilters {
    /// IEC 61672 A or C weighting as a cascade of biquads, by bilinear transform
    /// of the standard analog poles (20.6, 107.7, 737.9, 12194 Hz), normalised to
    /// the analytic curve at 1 kHz. Z returns no sections.
    ///
    /// Accuracy (checked in `SoundLevelTests`): within 0.1 dB of the analytic
    /// curve from 10 Hz to 4 kHz at 44.1 / 48 / 96 kHz. Above that the bilinear
    /// transform reads low: at 48 kHz −0.5 dB at 8 kHz, −1.2 dB at 10 kHz,
    /// −2.7 dB at 12.5 kHz, inside the IEC 61672 class 1 limits. For live music,
    /// where the A-weighted energy sits far below 8 kHz, the effect on LAeq is
    /// a few hundredths of a dB.
    public static func weightingSections(_ weighting: Weighting, sampleRate fs: Double) -> [Biquad] {
        let w1 = 2 * Double.pi * 20.598997
        let w2 = 2 * Double.pi * 107.65265
        let w3 = 2 * Double.pi * 737.86223
        let w4 = 2 * Double.pi * 12194.217
        var sections: [Biquad]
        switch weighting {
        case .z:
            return []
        case .c:
            sections = [
                .bilinear(num: (1, 0, 0), den: (1, 2 * w1, w1 * w1), sampleRate: fs),
                .bilinear(num: (0, 0, 1), den: (1, 2 * w4, w4 * w4), sampleRate: fs),
            ]
        case .a:
            sections = [
                .bilinear(num: (1, 0, 0), den: (1, 2 * w1, w1 * w1), sampleRate: fs),
                .bilinear(num: (1, 0, 0), den: (1, w2 + w3, w2 * w3), sampleRate: fs),
                .bilinear(num: (0, 0, 1), den: (1, 2 * w4, w4 * w4), sampleRate: fs),
            ]
        }
        // Put the whole gain in the first section's numerator.
        let want = pow(10, weightingGainDB(frequency: 1000, weighting) / 20)
        let have = Biquad.cascadeMagnitude(sections, atFrequency: 1000, sampleRate: fs)
        let g = want / have
        sections[0].b0 *= g; sections[0].b1 *= g; sections[0].b2 *= g
        return sections
    }
}

// MARK: - Sound level meter (Leq)

/// Equivalent continuous sound level from one microphone channel: A, C and Z
/// weighted Leq over 1 s, 1 min, a rolling 15 min (the window UK licence limits
/// are written in) and since reset.
///
/// Levels come back in dB relative to a full-scale sine (a full-scale sine reads
/// 0, like the rest of the app). Adding a calibration offset turns them into dB
/// SPL; see `SoundLevelCalibration`. The meter itself never guesses SPL.
public final class SoundLevelMeter {
    public struct Reading: Equatable, Sendable {
        /// Leq over the last 1 s (sliding in 100 ms steps). Nil until 1 s seen.
        public var laeq1s: Double?
        public var lceq1s: Double?
        /// Leq over the last `shortWindowSeconds` completed seconds (or fewer,
        /// while the window is still filling — see `shortCoveredSeconds`).
        public var laeqShort: Double?
        public var shortCoveredSeconds: Int
        /// Leq over the last `longWindowSeconds` completed seconds (rolling).
        public var laeqLong: Double?
        public var lceqLong: Double?
        public var longCoveredSeconds: Int
        /// Since the last reset.
        public var laeqTotal: Double?
        public var lceqTotal: Double?
        public var totalSeconds: Double
        /// Z-weighted Leq over the last 3 s and the spread (max − min) of its
        /// 100 ms steps, for checking a calibrator tone is steady.
        public var lzeq3s: Double?
        public var lz3sSpreadDB: Double?
        /// Highest absolute sample in the most recent chunk, dBFS.
        public var recentPeakDBFS: Double

        public init(laeq1s: Double?, lceq1s: Double?, laeqShort: Double?, shortCoveredSeconds: Int,
                    laeqLong: Double?, lceqLong: Double?, longCoveredSeconds: Int,
                    laeqTotal: Double?, lceqTotal: Double?, totalSeconds: Double,
                    lzeq3s: Double?, lz3sSpreadDB: Double?, recentPeakDBFS: Double) {
            self.laeq1s = laeq1s; self.lceq1s = lceq1s
            self.laeqShort = laeqShort; self.shortCoveredSeconds = shortCoveredSeconds
            self.laeqLong = laeqLong; self.lceqLong = lceqLong; self.longCoveredSeconds = longCoveredSeconds
            self.laeqTotal = laeqTotal; self.lceqTotal = lceqTotal; self.totalSeconds = totalSeconds
            self.lzeq3s = lzeq3s; self.lz3sSpreadDB = lz3sSpreadDB; self.recentPeakDBFS = recentPeakDBFS
        }
    }

    public let sampleRate: Double
    public let stepSamples: Int
    public let shortWindowSeconds: Int
    public let longWindowSeconds: Int

    private let aSections: [Biquad]
    private let cSections: [Biquad]
    private var aState: [BiquadState]
    private var cState: [BiquadState]

    // Current 100 ms step.
    private var stepA = 0.0, stepC = 0.0, stepZ = 0.0, stepFill = 0
    // Last 30 steps (3 s) of mean squares.
    private var stepRingA: [Double], stepRingC: [Double], stepRingZ: [Double]
    private var stepIndex = 0, stepsSeen = 0
    // Current second, built from 10 steps.
    private var secA = 0.0, secC = 0.0, secSteps = 0
    // Completed seconds, ring sized for the long window.
    private var secRingA: [Double], secRingC: [Double]
    private var secIndex = 0, secondsSeen = 0
    // Since reset.
    private var totalA = 0.0, totalC = 0.0, totalSteps = 0
    private var recentPeak: Float = 0

    public init?(sampleRate: Double, shortWindowSeconds: Int = 60, longWindowSeconds: Int = 900) {
        let step = Int((sampleRate * 0.1).rounded())
        guard sampleRate >= 8000, step > 0, shortWindowSeconds > 0,
              longWindowSeconds >= shortWindowSeconds else { return nil }
        self.sampleRate = sampleRate
        self.stepSamples = step
        self.shortWindowSeconds = shortWindowSeconds
        self.longWindowSeconds = longWindowSeconds
        aSections = BandFilters.weightingSections(.a, sampleRate: sampleRate)
        cSections = BandFilters.weightingSections(.c, sampleRate: sampleRate)
        aState = Array(repeating: BiquadState(), count: aSections.count)
        cState = Array(repeating: BiquadState(), count: cSections.count)
        stepRingA = Array(repeating: 0, count: 30)
        stepRingC = stepRingA
        stepRingZ = stepRingA
        secRingA = Array(repeating: 0, count: longWindowSeconds)
        secRingC = secRingA
    }

    public func process(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress { process(base, count: buf.count) }
        }
    }

    public func process(_ x: UnsafePointer<Float>, count: Int) {
        var peak: Float = 0
        var offset = 0
        while offset < count {
            let n = min(count - offset, stepSamples - stepFill)
            var sa = 0.0, sc = 0.0, sz = 0.0
            for i in offset..<(offset + n) {
                let v = x[i]
                peak = max(peak, abs(v))
                let z = Double(v)
                var a = z
                for s in 0..<aSections.count { a = aState[s].process(a, aSections[s]) }
                var c = z
                for s in 0..<cSections.count { c = cState[s].process(c, cSections[s]) }
                sa += a * a; sc += c * c; sz += z * z
            }
            for s in 0..<aState.count { aState[s].flushDenormals() }
            for s in 0..<cState.count { cState[s].flushDenormals() }
            stepA += sa; stepC += sc; stepZ += sz
            stepFill += n
            offset += n
            if stepFill == stepSamples { completeStep() }
        }
        recentPeak = peak
    }

    private func completeStep() {
        let n = Double(stepSamples)
        let a = stepA / n, c = stepC / n, z = stepZ / n
        stepA = 0; stepC = 0; stepZ = 0; stepFill = 0
        stepRingA[stepIndex] = a; stepRingC[stepIndex] = c; stepRingZ[stepIndex] = z
        stepIndex = (stepIndex + 1) % stepRingA.count
        stepsSeen += 1
        totalA += a; totalC += c; totalSteps += 1

        secA += a; secC += c; secSteps += 1
        if secSteps == 10 {
            secRingA[secIndex] = secA / 10
            secRingC[secIndex] = secC / 10
            secIndex = (secIndex + 1) % longWindowSeconds
            secondsSeen += 1
            secA = 0; secC = 0; secSteps = 0
        }
    }

    public var reading: Reading {
        func stepMean(_ ring: [Double], _ k: Int) -> Double? {
            guard stepsSeen >= k else { return nil }
            var s = 0.0
            for j in 1...k { s += ring[(stepIndex - j + ring.count) % ring.count] }
            return s / Double(k)
        }
        func secMean(_ ring: [Double], _ window: Int) -> (Double?, Int) {
            let k = min(window, secondsSeen)
            guard k > 0 else { return (nil, 0) }
            var s = 0.0
            for j in 1...k { s += ring[(secIndex - j + longWindowSeconds) % longWindowSeconds] }
            return (s / Double(k), k)
        }
        let (aShort, shortK) = secMean(secRingA, shortWindowSeconds)
        let (aLong, longK) = secMean(secRingA, longWindowSeconds)
        let (cLong, _) = secMean(secRingC, longWindowSeconds)

        var spread: Double? = nil
        if stepsSeen >= 30 {
            let levels = stepRingZ.map(Self.db)
            spread = (levels.max() ?? 0) - (levels.min() ?? 0)
        }
        return Reading(
            laeq1s: stepMean(stepRingA, 10).map(Self.db),
            lceq1s: stepMean(stepRingC, 10).map(Self.db),
            laeqShort: aShort.map(Self.db), shortCoveredSeconds: shortK,
            laeqLong: aLong.map(Self.db), lceqLong: cLong.map(Self.db), longCoveredSeconds: longK,
            laeqTotal: totalSteps > 0 ? Self.db(totalA / Double(totalSteps)) : nil,
            lceqTotal: totalSteps > 0 ? Self.db(totalC / Double(totalSteps)) : nil,
            totalSeconds: Double(totalSteps) / 10,
            lzeq3s: stepMean(stepRingZ, 30).map(Self.db),
            lz3sSpreadDB: spread,
            recentPeakDBFS: recentPeak > 0 ? 20 * log10(Double(recentPeak)) : -.infinity)
    }

    /// Clear the Leq windows and totals. Filters keep running.
    public func resetLevels() {
        stepRingA = stepRingA.map { _ in 0 }; stepRingC = stepRingA; stepRingZ = stepRingA
        stepIndex = 0; stepsSeen = 0
        stepA = 0; stepC = 0; stepZ = 0; stepFill = 0
        secA = 0; secC = 0; secSteps = 0
        secRingA = secRingA.map { _ in 0 }; secRingC = secRingA
        secIndex = 0; secondsSeen = 0
        totalA = 0; totalC = 0; totalSteps = 0
    }

    /// Mean square → dB re a full-scale sine (whose mean square is 0.5).
    static func db(_ meanSquare: Double) -> Double {
        meanSquare > 0 ? 10 * log10(2 * meanSquare) : -.infinity
    }
}

// MARK: - Calibration

/// Turning a microphone's dBFS reading into dB SPL with an acoustic calibrator.
/// Refuses rather than guessing: an unsteady, clipped or near-silent reading
/// gives an error, not an offset.
public enum SoundLevelCalibration {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notEnoughAudio
        case tooQuiet(dbfs: Double)
        case clipped(peakDBFS: Double)
        case unsteady(spreadDB: Double)

        public var description: String {
            switch self {
            case .notEnoughAudio:
                return "Need 3 s of calibrator tone first."
            case .tooQuiet(let l):
                return String(format: "Calibrator reads %.1f dBFS — too quiet to trust. Check the mic is in the calibrator and the input gain is up.", l)
            case .clipped(let p):
                return String(format: "Input is clipping (peak %.1f dBFS). Turn the gain down and try again.", p)
            case .unsteady(let s):
                return String(format: "Level is moving %.1f dB over 3 s — not a steady calibrator tone. Seat the calibrator and hold still.", s)
            }
        }
    }

    /// Offset to add to dBFS readings to get dB SPL.
    /// - Parameters:
    ///   - lzeq3s: Z-weighted Leq over the last 3 s, dB re full-scale sine.
    ///   - spreadDB: max − min of its 100 ms steps.
    ///   - peakDBFS: recent sample peak.
    ///   - referenceSPL: the calibrator's level (94 or 114 dB).
    public static func offset(lzeq3s: Double?, spreadDB: Double?, peakDBFS: Double,
                              referenceSPL: Double) -> Result<Double, Failure> {
        guard let level = lzeq3s, let spread = spreadDB else { return .failure(.notEnoughAudio) }
        if peakDBFS >= -0.1 { return .failure(.clipped(peakDBFS: peakDBFS)) }
        if level < -70 { return .failure(.tooQuiet(dbfs: level)) }
        if spread > 0.5 { return .failure(.unsteady(spreadDB: spread)) }
        return .success(referenceSPL - level)
    }
}
