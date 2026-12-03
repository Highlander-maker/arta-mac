import XCTest
@testable import ArtaDSP

/// EBU R 128 / BS.1770 meter checks. Every expected value here is either from
/// the published standard (the 48 kHz K-weighting table) or follows from the
/// definitions with pencil-and-paper maths, in the style of the EBU Tech 3341 /
/// 3342 synthetic test signals (stereo 1 kHz sines at set levels). The official
/// EBU test WAVs are the next step up; these prove the maths and the windows.
final class LoudnessTests: XCTestCase {

    // MARK: Signal helpers

    /// A 1 kHz sine whose *peak* is `dbfs`, for `seconds`, phase-continuous
    /// across calls via `phase`.
    private func sine(_ dbfs: Double, seconds: Double, fs: Double, freq: Double = 1000,
                      phase: inout Double) -> [Float] {
        let n = Int((seconds * fs).rounded())
        let a = pow(10, dbfs / 20)
        let dphi = 2 * Double.pi * freq / fs
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            out[i] = Float(a * sin(phase))
            phase += dphi
        }
        phase = fmod(phase, 2 * Double.pi)
        return out
    }

    /// Segments of (dBFS, seconds) joined into one signal.
    private func sequence(_ segments: [(Double, Double)], fs: Double = 48000) -> [Float] {
        var phase = 0.0
        return segments.flatMap { sine($0.0, seconds: $0.1, fs: fs, phase: &phase) }
    }

    private func stereoMeter(fs: Double = 48000, truePeak: Bool = false) -> LoudnessMeter {
        LoudnessMeter(sampleRate: fs, channelWeights: [1, 1], measureTruePeak: truePeak)!
    }

    /// Feeds the same signal to every channel in 0.1 s-ish ragged chunks (to
    /// exercise step boundaries that don't line up with buffers).
    private func feed(_ meter: LoudnessMeter, _ signal: [Float], chunk: Int = 1531) {
        var i = 0
        while i < signal.count {
            let slice = Array(signal[i..<min(i + chunk, signal.count)])
            meter.process(Array(repeating: slice, count: meter.channelCount))
            i += chunk
        }
    }

    // MARK: K-weighting

    func testKWeightingMatchesBS1770TableAt48k() {
        let s = KWeighting.shelf(sampleRate: 48000)
        XCTAssertEqual(s.b0, 1.53512485958697, accuracy: 1e-10)
        XCTAssertEqual(s.b1, -2.69169618940638, accuracy: 1e-10)
        XCTAssertEqual(s.b2, 1.19839281085285, accuracy: 1e-10)
        XCTAssertEqual(s.a1, -1.69065929318241, accuracy: 1e-10)
        XCTAssertEqual(s.a2, 0.73248077421585, accuracy: 1e-10)
        let h = KWeighting.highPass(sampleRate: 48000)
        XCTAssertEqual(h.b0, 1); XCTAssertEqual(h.b1, -2); XCTAssertEqual(h.b2, 1)
        XCTAssertEqual(h.a1, -1.99004745483398, accuracy: 1e-10)
        XCTAssertEqual(h.a2, 0.99007225036621, accuracy: 1e-10)
    }

    // MARK: Level calibration (Tech 3341 style: stereo 1 kHz sine)

    func testStereoSineAtMinus23ReadsMinus23() {
        let m = stereoMeter()
        feed(m, sequence([(-23, 20)]))
        XCTAssertEqual(m.momentary!, -23, accuracy: 0.1)
        XCTAssertEqual(m.shortTerm!, -23, accuracy: 0.1)
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
    }

    func testStereoSineAtMinus33ReadsMinus33() {
        let m = stereoMeter()
        feed(m, sequence([(-33, 20)]))
        XCTAssertEqual(m.momentary!, -33, accuracy: 0.1)
        XCTAssertEqual(m.shortTerm!, -33, accuracy: 0.1)
        XCTAssertEqual(m.integrated!, -33, accuracy: 0.1)
    }

    func testOtherSampleRatesReadTheSame() {
        for fs in [44100.0, 96000.0] {
            let m = stereoMeter(fs: fs)
            feed(m, sequence([(-23, 10)], fs: fs))
            XCTAssertEqual(m.integrated!, -23, accuracy: 0.1, "fs \(fs)")
        }
    }

    func testDualMonoMatchesStereo() {
        let mono = LoudnessMeter(sampleRate: 48000, channelWeights: [2], measureTruePeak: false)!
        feed(mono, sequence([(-23, 10)]))
        XCTAssertEqual(mono.integrated!, -23, accuracy: 0.1)

        let single = LoudnessMeter(sampleRate: 48000, channelWeights: [1], measureTruePeak: false)!
        feed(single, sequence([(-23, 10)]))
        XCTAssertEqual(single.integrated!, -26.01, accuracy: 0.1, "one leg alone is 3 dB down")
    }

    func testSurroundChannelWeights() {
        // L, R at −28, C at −24, Ls/Rs at −30 dBFS with the 1.41 surround weight:
        // (2·10^−2.8 + 10^−2.4 + 2·1.41·10^−3) / 2 → −23.0 LUFS.
        let m = LoudnessMeter(sampleRate: 48000, channelWeights: [1, 1, 1, 1.41, 1.41],
                              measureTruePeak: false)!
        let l = sequence([(-28, 10)]), c = sequence([(-24, 10)]), s = sequence([(-30, 10)])
        var i = 0
        while i < l.count {
            let r = i..<min(i + 4800, l.count)
            m.process([Array(l[r]), Array(l[r]), Array(c[r]), Array(s[r]), Array(s[r])])
            i += 4800
        }
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
    }

    // MARK: Gating (Tech 3341 style)

    func testRelativeGateDropsQuietSections() {
        let m = stereoMeter()
        feed(m, sequence([(-36, 10), (-23, 60), (-36, 10)]))
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
    }

    func testAbsoluteGateDropsNearSilence() {
        let m = stereoMeter()
        feed(m, sequence([(-72, 10), (-36, 10), (-23, 60), (-36, 10), (-72, 10)]))
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
    }

    func testIntegratedAveragesEnergyNotDecibels() {
        let m = stereoMeter()
        feed(m, sequence([(-26, 20), (-20, 20.1), (-26, 20)]))
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
    }

    func testAbsoluteGateOnItsOwn() {
        // Everything at −72: below the −70 LUFS absolute gate, so no reading.
        let quiet = stereoMeter()
        feed(quiet, sequence([(-72, 5)]))
        XCTAssertNil(quiet.integrated)
        // Everything at −68: above it, so it reads.
        let justAbove = stereoMeter()
        feed(justAbove, sequence([(-68, 5)]))
        XCTAssertEqual(justAbove.integrated!, -68, accuracy: 0.1)
    }

    func testSilenceHasNoIntegratedReading() {
        let m = stereoMeter()
        feed(m, [Float](repeating: 0, count: 48000 * 5))
        XCTAssertNil(m.integrated)
        XCTAssertNil(m.loudnessRange)
        XCTAssertEqual(m.momentary, -.infinity)
    }

    // MARK: Windows

    func testNothingUntilWindowsFill() {
        let m = stereoMeter()
        feed(m, sequence([(-23, 0.35)]))
        XCTAssertNil(m.momentary, "M needs 400 ms")
        feed(m, sequence([(-23, 0.1)]))
        XCTAssertNotNil(m.momentary)
        XCTAssertNil(m.shortTerm, "S needs 3 s")
    }

    func testMomentaryWindowIs400ms() {
        // 100 ms of tone in silence fills one of the four 100 ms steps → −6.02 dB.
        let m = stereoMeter()
        feed(m, [Float](repeating: 0, count: 48000))
        feed(m, sequence([(-20, 0.1)]), chunk: 4800)
        var readings: [Double] = []
        for _ in 0..<6 {
            readings.append(m.momentary!)
            feed(m, [Float](repeating: 0, count: 4800), chunk: 4800)
        }
        for r in readings.prefix(4) { XCTAssertEqual(r, -26.02, accuracy: 0.15) }
        XCTAssertLessThan(readings[4], -60, "tone has left the 400 ms window")
    }

    func testShortTermWindowIs3s() {
        // 300 ms of tone inside 3 s → −10 dB.
        let m = stereoMeter()
        feed(m, [Float](repeating: 0, count: 48000 * 3))
        feed(m, sequence([(-20, 0.3)]), chunk: 4800)
        XCTAssertEqual(m.shortTerm!, -30, accuracy: 0.15)
        feed(m, [Float](repeating: 0, count: 48000 * 2), chunk: 4800)
        XCTAssertEqual(m.shortTerm!, -30, accuracy: 0.15, "still inside the 3 s window")
        feed(m, [Float](repeating: 0, count: 4800 * 10), chunk: 4800)
        XCTAssertLessThan(m.shortTerm!, -60, "gone after 3 s")
    }

    func testShortTermIsSteadyOnAThreeSecondPattern() {
        // 1.34 s at −20 then 1.66 s at −30, repeated: every 3 s window holds the
        // same energy, (1.34·10^−2 + 1.66·10^−3) / 3 → −23.0.
        let m = stereoMeter()
        var phase = 0.0
        var values: [Double] = []
        for _ in 0..<5 {
            for seg in [(-20.0, 1.34), (-30.0, 1.66)] {
                let sig = sine(seg.0, seconds: seg.1, fs: 48000, phase: &phase)
                var i = 0
                while i < sig.count {
                    let r = i..<min(i + 4800, sig.count)
                    m.process([Array(sig[r]), Array(sig[r])])
                    if let s = m.shortTerm, m.integratedSeconds > 3.1 { values.append(s) }
                    i += 4800
                }
            }
        }
        XCTAssertFalse(values.isEmpty)
        for v in values { XCTAssertEqual(v, -23, accuracy: 0.1) }
    }

    // MARK: Loudness range (Tech 3342 style)

    func testLoudnessRange() {
        let cases: [([(Double, Double)], Double)] = [
            ([(-20, 20), (-30, 20)], 10),
            ([(-20, 20), (-15, 20)], 5),
            ([(-40, 20), (-20, 20)], 20),
            ([(-50, 20), (-35, 20), (-20, 20), (-35, 20), (-50, 20)], 15),  // −50 falls under the −20 LU gate
        ]
        for (segments, expected) in cases {
            let m = stereoMeter()
            feed(m, sequence(segments))
            XCTAssertEqual(m.loudnessRange!, expected, accuracy: 1, "\(segments)")
        }
    }

    func testLoudnessRangePercentilesOnAnEvenSpread() {
        // 101 short-term values spread evenly from −40 to −20 LUFS: the 10th to
        // 95th percentile span is 0.85 × 20 = 17 LU. Ten values at −60 sit more
        // than 20 LU under the mean and must be gated out, not stretch the range.
        let even = (0...100).map { LoudnessMeter.energy(-40 + Double($0) * 0.2) }
        XCTAssertEqual(LoudnessMeter.loudnessRange(shortTermEnergies: even)!, 17, accuracy: 0.25)
        let withQuiet = even + Array(repeating: LoudnessMeter.energy(-60), count: 10)
        XCTAssertEqual(LoudnessMeter.loudnessRange(shortTermEnergies: withQuiet)!, 17, accuracy: 0.25)
    }

    // MARK: Pause / reset

    func testPausedAudioDoesNotCount() {
        let m = stereoMeter()
        feed(m, sequence([(-23, 10)]))
        m.isIntegrating = false
        feed(m, sequence([(-10, 10)]))
        XCTAssertEqual(m.integrated!, -23, accuracy: 0.1)
        XCTAssertEqual(m.momentary!, -10, accuracy: 0.1, "M keeps running while paused")
        XCTAssertEqual(m.integratedSeconds, 10, accuracy: 0.11)
    }

    func testResetIntegrationKeepsLiveWindows() {
        let m = stereoMeter()
        feed(m, sequence([(-30, 5)]))
        m.resetIntegration()
        XCTAssertNil(m.integrated)
        XCTAssertNotNil(m.shortTerm)
        feed(m, sequence([(-20, 5)]))
        XCTAssertEqual(m.integrated!, -20, accuracy: 0.15)
        XCTAssertEqual(m.maxMomentary, -20, accuracy: 0.1)
    }

    // MARK: True peak

    /// A sine at fs/4 with a 45° phase: every sample lands at ±0.707 of the real
    /// peak, so sample peak reads 3 dB low. True peak must find the real one.
    func testTruePeakFindsIntersamplePeaks() {
        let fs = 48000.0, amp = 0.5
        let n = 4800
        let x: [Float] = (0..<n).map { i in
            Float(amp * sin(2 * Double.pi * 12000 * Double(i) / fs + Double.pi / 4))
        }
        let samplePeak = 20 * log10(Double(x.map(abs).max()!))
        XCTAssertEqual(samplePeak, -9.03, accuracy: 0.01)

        let d = TruePeakDetector()
        x.withUnsafeBufferPointer { d.process($0.baseAddress!, count: n) }
        XCTAssertEqual(d.maxDBTP, 20 * log10(amp), accuracy: 0.2)
    }

    func testTruePeakOnLowFrequencyMatchesSamplePeak() {
        let fs = 48000.0
        let x: [Float] = (0..<4800).map { i in Float(0.5 * sin(2 * Double.pi * 997 * Double(i) / fs)) }
        let d = TruePeakDetector()
        x.withUnsafeBufferPointer { d.process($0.baseAddress!, count: x.count) }
        XCTAssertEqual(d.maxDBTP, -6.02, accuracy: 0.05)
    }

    func testTruePeakNeverBelowSamplePeak() {
        var rng = SystemRandomNumberGenerator()
        let x: [Float] = (0..<9600).map { _ in Float.random(in: -0.8...0.8, using: &rng) }
        let d = TruePeakDetector()
        x.withUnsafeBufferPointer { d.process($0.baseAddress!, count: x.count) }
        XCTAssertGreaterThanOrEqual(d.maxAbs, Double(x.map(abs).max()!) - 1e-9)
    }

    func testMeterReportsTruePeakPerChannel() {
        let m = stereoMeter(truePeak: true)
        let loud = sequence([(-6, 1)]), quiet = sequence([(-20, 1)])
        m.process([loud, quiet])
        let tp = m.truePeakDBTP!
        XCTAssertEqual(tp[0], -6, accuracy: 0.1)
        XCTAssertEqual(tp[1], -20, accuracy: 0.1)
    }
}
