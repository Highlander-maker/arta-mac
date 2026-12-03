import XCTest
@testable import ArtaDSP

/// Complex (vector) phase smoothing, as drawn on the FR plot's phase strip.
/// Each property is checked against a closed-form answer: the phase strip is
/// what a crossover gets aligned by, so "it looks smoother" isn't evidence.
final class PhaseSmoothingTests: XCTestCase {
    private let fs = 48_000.0
    private let fft = 65_536
    private var bins: Int { fft / 2 + 1 }
    /// Built once: a computed array here made one test take ten minutes.
    private lazy var freqs: [Double] = (0..<bins).map { Double($0) * fs / Double(fft) }

    private func bin(_ f: Double) -> Int { Int((f / (fs / Double(fft))).rounded()) }

    /// Wrapped difference a − b in degrees, in −180…180.
    private func wrapDiff(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// e^{−jωτ}: a pure delay.
    private func delay(_ tau: Double) -> (re: [Float], im: [Float]) {
        let f = freqs
        return (f.map { Float(cos(-2 * .pi * $0 * tau)) }, f.map { Float(sin(-2 * .pi * $0 * tau)) })
    }

    func testNoSmoothingIsExactlyThePlainPhase() {
        let (re, im) = delay(0.0031)
        let plain = Summation.phaseDegrees(re: re, im: im, frequencies: freqs, removingDelay: 0.001)
        let n0 = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs, removingDelay: 0.001,
                                                sampleRate: fs, fftSize: fft, n: 0)
        XCTAssertEqual(plain, n0)
    }

    func testRemovedDelaySmoothsToZero() {
        let (re, im) = delay(0.0123)
        let ph = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs, removingDelay: 0.0123,
                                                sampleRate: fs, fftSize: fft, n: 6)
        for f in [30.0, 90, 400, 2_000, 9_000, 18_000] {
            XCTAssertEqual(Double(ph[bin(f)]), 0, accuracy: 0.05, "at \(f) Hz")
        }
    }

    /// A residual delay (a trial delay, say) must still show as the right phase
    /// after smoothing, not get averaged away.
    func testResidualDelayStillReadsCorrectly() {
        let (re, im) = delay(0.0005)
        let ph = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs, removingDelay: 0,
                                                sampleRate: fs, fftSize: fft, n: 6)
        for f in [100.0, 200, 500, 1_000] {
            let expected = -360 * f * 0.0005
            XCTAssertEqual(wrapDiff(Double(ph[bin(f)]), expected), 0, accuracy: 1.0, "at \(f) Hz")
        }
    }

    /// Phase sitting on the ±180° wrap: smoothing the degrees would average
    /// +179 and −179 to 0, a 180° error. Smoothing the complex values can't.
    func testWrapPointSurvivesSmoothing() {
        var re = [Float](repeating: 0, count: bins), im = re
        for i in 0..<bins {
            let deg = i % 2 == 0 ? 179.0 : -179.0
            re[i] = Float(cos(deg * .pi / 180)); im[i] = Float(sin(deg * .pi / 180))
        }
        let ph = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs,
                                                sampleRate: fs, fftSize: fft, n: 6)
        for f in [200.0, 1_000, 8_000] {
            XCTAssertGreaterThan(abs(Double(ph[bin(f)])), 179.5, "at \(f) Hz")
        }
    }

    /// Random ±30° jitter (17° RMS) on a constant 45°: smoothing has to pull it
    /// in hard. A 1/6-octave window holds ~80 bins at 500 Hz and thousands up
    /// high, so the residual should be about 17°/√80 ≈ 2° at worst, far less above.
    func testJitterIsAveragedOut() {
        var rng: UInt64 = 0x9E3779B97F4A7C15
        func rand() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53)
        }
        var re = [Float](repeating: 0, count: bins), im = re
        for i in 0..<bins {
            let deg = 45 + (rand() - 0.5) * 60
            re[i] = Float(cos(deg * .pi / 180)); im[i] = Float(sin(deg * .pi / 180))
        }
        let ph = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs,
                                                sampleRate: fs, fftSize: fft, n: 6)
        var worst = 0.0, sumSq = 0.0, count = 0.0
        for i in bin(500)...bin(15_000) {
            let d = Double(ph[i]) - 45
            worst = max(worst, abs(d)); sumSq += d * d; count += 1
        }
        XCTAssertLessThan((sumSq / count).squareRoot(), 1.0, "RMS deviation 500 Hz–15 kHz")
        XCTAssertLessThan(worst, 6.0, "worst deviation 500 Hz–15 kHz")
    }

    /// A real crossover's phase is smooth already, so 1/6-octave smoothing must
    /// leave it where it is: LR4 low-pass at 90 Hz behind a 14 ms arrival.
    func testSmoothResponseIsLeftInPlace() {
        let tau = 0.014
        var re = [Float](repeating: 0, count: bins), im = re
        var truth = [Double](repeating: 0, count: bins)
        let fr = freqs
        for i in 1..<bins {
            let w = fr[i] / 90
            // Butterworth 2nd-order LP squared = LR4: 1 / (1 − w² + j√2 w)²
            let dRe = 1 - w * w, dIm = 2.0.squareRoot() * w
            let d2Re = dRe * dRe - dIm * dIm, d2Im = 2 * dRe * dIm
            let mag2 = d2Re * d2Re + d2Im * d2Im
            var hRe = d2Re / mag2, hIm = -d2Im / mag2
            truth[i] = atan2(hIm, hRe) * 180 / .pi
            let c = cos(-2 * .pi * fr[i] * tau), s = sin(-2 * .pi * fr[i] * tau)
            (hRe, hIm) = (hRe * c - hIm * s, hRe * s + hIm * c)
            re[i] = Float(hRe); im[i] = Float(hIm)
        }
        let ph = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs, removingDelay: tau,
                                                sampleRate: fs, fftSize: fft, n: 6)
        var worst = 0.0
        for f in stride(from: 20.0, through: 400, by: 5) {
            worst = max(worst, abs(wrapDiff(Double(ph[bin(f)]), truth[bin(f)])))
        }
        XCTAssertLessThan(worst, 3.0, "worst error 20–400 Hz")
    }
}

/// The alignment claim the phase strip rests on: with every curve's phase on
/// ONE reference (the overlay's arrival), the trial delay at which the two
/// phase traces lie on top of each other through the crossover is the same
/// delay at which the vector sum has no notch. With each curve on its own
/// arrival (how smARTA drew it before 2 Dec 2026) they disagree.
final class AlignmentReferenceTests: XCTestCase {
    private let fs = 48_000.0
    private let fft = 65_536

    /// LR4 low/high-pass at 90 Hz behind a pure delay, complex, sample-0 referenced.
    private func lr4(highPass: Bool, arrival: Double, freqs: [Double]) -> (re: [Float], im: [Float]) {
        var re = [Float](repeating: 0, count: freqs.count), im = re
        for i in 1..<freqs.count {
            let w = freqs[i] / 90
            let dRe = 1 - w * w, dIm = 2.0.squareRoot() * w
            let d2Re = dRe * dRe - dIm * dIm, d2Im = 2 * dRe * dIm
            let mag2 = d2Re * d2Re + d2Im * d2Im
            // 1/D² (low-pass) or w⁴/D² (high-pass; (jw)⁴ = w⁴)
            let num = highPass ? w * w * w * w : 1
            var hRe = num * d2Re / mag2, hIm = -num * d2Im / mag2
            let c = cos(-2 * .pi * freqs[i] * arrival), s = sin(-2 * .pi * freqs[i] * arrival)
            (hRe, hIm) = (hRe * c - hIm * s, hRe * s + hIm * c)
            re[i] = Float(hRe); im[i] = Float(hIm)
        }
        return (re, im)
    }

    func testCommonReferencePhaseMatchIsWhereTheSumIsFlat() {
        let bins = fft / 2 + 1
        let freqs = (0..<bins).map { Double($0) * fs / Double(fft) }
        let subArrival = 0.0142, topArrival = 0.0120
        let sub = lr4(highPass: false, arrival: subArrival, freqs: freqs)
        let top = lr4(highPass: true, arrival: topArrival, freqs: freqs)
        let xo = Int((90 / (fs / Double(fft))).rounded())

        /// Phase gap at the crossover between the sub and the top delayed by τ,
        /// both referenced to the sub's arrival; and the sum's level there.
        func probe(_ tau: Double) -> (gap: Double, sumDB: Double) {
            let d = Summation.delayed(hRe: top.re, hIm: top.im, frequencies: freqs, seconds: tau)
            let pSub = Summation.phaseDegrees(re: sub.re, im: sub.im, frequencies: freqs, removingDelay: subArrival)
            let pTop = Summation.phaseDegrees(re: d.re, im: d.im, frequencies: freqs, removingDelay: subArrival)
            var gap = Double(pTop[xo] - pSub[xo]).truncatingRemainder(dividingBy: 360)
            if gap > 180 { gap -= 360 } else if gap < -180 { gap += 360 }
            let s = Summation.sum(aRe: sub.re, aIm: sub.im, bRe: d.re, bIm: d.im)!
            return (gap, Double(Summation.magnitudeDB(re: s.re, im: s.im)[xo]))
        }

        // Aligned: τ = sub − top arrival = +2.2 ms. Phases match, sum is the
        // full LR4 sum (0 dB: each leg is −6 dB at fc, in phase).
        let aligned = probe(subArrival - topArrival)
        XCTAssertEqual(aligned.gap, 0, accuracy: 0.5)
        XCTAssertEqual(aligned.sumDB, 0, accuracy: 0.1)

        // At τ = 0 the arrivals differ by 2.2 ms: 71° apart at 90 Hz, and the
        // sum shows it.
        let raw = probe(0)
        XCTAssertEqual(abs(raw.gap), 360 * 90 * 0.0022, accuracy: 1)
        XCTAssertLessThan(raw.sumDB, -1.0)

        // Each curve on its own arrival (the old display) claims a match at
        // τ = 0, where the sum is plainly not flat: the bug this replaces.
        let ownSub = Summation.phaseDegrees(re: sub.re, im: sub.im, frequencies: freqs, removingDelay: subArrival)
        let ownTop = Summation.phaseDegrees(re: top.re, im: top.im, frequencies: freqs, removingDelay: topArrival)
        XCTAssertEqual(Double(ownTop[xo] - ownSub[xo]), 0, accuracy: 0.5)
    }

    func testShiftedPhaseEqualsPhaseOfDelayedSpectrum() {
        let bins = fft / 2 + 1
        let freqs = (0..<bins).map { Double($0) * fs / Double(fft) }
        let top = lr4(highPass: true, arrival: 0.012, freqs: freqs)
        let base = Summation.phaseDegrees(re: top.re, im: top.im, frequencies: freqs, removingDelay: 0.0142)
        let d = Summation.delayed(hRe: top.re, hIm: top.im, frequencies: freqs, seconds: 0.0017)
        let direct = Summation.phaseDegrees(re: d.re, im: d.im, frequencies: freqs, removingDelay: 0.0142)
        let shifted = Summation.shiftedPhaseDegrees(base, frequencies: freqs, seconds: 0.0017)
        let flipped = Summation.shiftedPhaseDegrees(base, frequencies: freqs, seconds: 0.0017, flip: true)
        for i in stride(from: 50, to: bins, by: 997) {
            var e = Double(shifted[i] - direct[i]).truncatingRemainder(dividingBy: 360)
            if e > 180 { e -= 360 } else if e < -180 { e += 360 }
            XCTAssertEqual(e, 0, accuracy: 0.01, "bin \(i)")
            var f = Double(flipped[i] - direct[i]).truncatingRemainder(dividingBy: 360)
            if f < 0 { f += 360 }
            XCTAssertEqual(f, 180, accuracy: 0.01, "bin \(i) flipped")
        }
    }
}
