import XCTest
@testable import ArtaDSP

final class SoundLevelTests: XCTestCase {

    private func sine(_ dbfs: Double, freq: Double, seconds: Double, fs: Double = 48000) -> [Float] {
        let a = pow(10, dbfs / 20)
        return (0..<Int(seconds * fs)).map { i in Float(a * sin(2 * Double.pi * freq * Double(i) / fs)) }
    }

    // MARK: Weighting filters vs the IEC 61672 analytic curves

    private func weightingError(_ w: BandFilters.Weighting, f: Double, fs: Double) -> Double {
        let sections = BandFilters.weightingSections(w, sampleRate: fs)
        let digital = 20 * log10(Biquad.cascadeMagnitude(sections, atFrequency: f, sampleRate: fs))
        return digital - BandFilters.weightingGainDB(frequency: f, w)
    }

    func testWeightingFiltersMatchAnalyticToFourKilohertz() {
        let freqs: [Double] = [10, 20, 31.5, 63, 125, 250, 500, 1000, 2000, 4000]
        for fs in [44100.0, 48000, 96000] {
            for w in [BandFilters.Weighting.a, .c] {
                for f in freqs {
                    XCTAssertEqual(weightingError(w, f: f, fs: fs), 0, accuracy: 0.1,
                                   "\(w) at \(f) Hz, fs \(fs)")
                }
            }
        }
    }

    func testWeightingHighFrequencyErrorIsBounded() {
        // Bilinear transform reads low near Nyquist. At 48 kHz these are the
        // measured errors (−0.54 / −1.22 / −2.67 dB); assert they don't get worse.
        XCTAssertGreaterThan(weightingError(.a, f: 8000, fs: 48000), -0.6)
        XCTAssertGreaterThan(weightingError(.a, f: 10000, fs: 48000), -1.3)
        XCTAssertGreaterThan(weightingError(.a, f: 12500, fs: 48000), -2.8)
        XCTAssertGreaterThan(weightingError(.a, f: 10000, fs: 96000), -0.3)
    }

    // MARK: Levels

    func testOneKilohertzReadsTheSameOnAllWeightings() {
        let m = SoundLevelMeter(sampleRate: 48000)!
        m.process(sine(-20, freq: 1000, seconds: 3))
        let r = m.reading
        XCTAssertEqual(r.laeq1s!, -20, accuracy: 0.05)
        XCTAssertEqual(r.lceq1s!, -20, accuracy: 0.05)
        XCTAssertEqual(r.lzeq3s!, -20, accuracy: 0.05)
        XCTAssertLessThan(r.lz3sSpreadDB!, 0.05)
    }

    func testHundredHertzIsWeighted() {
        let m = SoundLevelMeter(sampleRate: 48000)!
        m.process(sine(-20, freq: 100, seconds: 3))
        let r = m.reading
        XCTAssertEqual(r.laeq1s!, -20 + BandFilters.weightingGainDB(frequency: 100, .a), accuracy: 0.1)
        XCTAssertEqual(r.lceq1s!, -20 + BandFilters.weightingGainDB(frequency: 100, .c), accuracy: 0.1)
        XCTAssertEqual(r.lzeq3s!, -20, accuracy: 0.05)
    }

    func testRollingWindowsAndTotal() {
        // Short window 5 s, long window 10 s so the test stays quick.
        let m = SoundLevelMeter(sampleRate: 48000, shortWindowSeconds: 5, longWindowSeconds: 10)!
        m.process(sine(-10, freq: 1000, seconds: 10))
        m.process(sine(-30, freq: 1000, seconds: 5))
        let r = m.reading
        XCTAssertEqual(r.shortCoveredSeconds, 5)
        XCTAssertEqual(r.longCoveredSeconds, 10)
        XCTAssertEqual(r.laeqShort!, -30, accuracy: 0.1, "last 5 s are all −30")
        // Long window: 5 s at −10 and 5 s at −30.
        let expectLong = 10 * log10((5 * pow(10, -1.0) + 5 * pow(10, -3.0)) / 10)
        XCTAssertEqual(r.laeqLong!, expectLong, accuracy: 0.1)
        // Total: 10 s at −10 and 5 s at −30.
        let expectTotal = 10 * log10((10 * pow(10, -1.0) + 5 * pow(10, -3.0)) / 15)
        XCTAssertEqual(r.laeqTotal!, expectTotal, accuracy: 0.1)
        XCTAssertEqual(r.totalSeconds, 15, accuracy: 0.01)
    }

    func testWindowReportsPartialCoverageWhileFilling() {
        let m = SoundLevelMeter(sampleRate: 48000, shortWindowSeconds: 5, longWindowSeconds: 10)!
        m.process(sine(-20, freq: 1000, seconds: 3.05))
        let r = m.reading
        XCTAssertEqual(r.longCoveredSeconds, 3, "only completed seconds count")
        XCTAssertEqual(r.laeqLong!, -20, accuracy: 0.05)
    }

    func testReset() {
        let m = SoundLevelMeter(sampleRate: 48000)!
        m.process(sine(-20, freq: 1000, seconds: 2))
        m.resetLevels()
        let r = m.reading
        XCTAssertNil(r.laeq1s)
        XCTAssertNil(r.laeqTotal)
        XCTAssertEqual(r.longCoveredSeconds, 0)
    }

    // MARK: Calibration

    func testCalibrationOffset() {
        let m = SoundLevelMeter(sampleRate: 48000)!
        m.process(sine(-30, freq: 1000, seconds: 3.5))
        let r = m.reading
        let result = SoundLevelCalibration.offset(lzeq3s: r.lzeq3s, spreadDB: r.lz3sSpreadDB,
                                                  peakDBFS: r.recentPeakDBFS, referenceSPL: 94)
        XCTAssertEqual(try result.get(), 124, accuracy: 0.05)
    }

    func testCalibrationRefusesBadInput() {
        XCTAssertEqual(SoundLevelCalibration.offset(lzeq3s: nil, spreadDB: nil, peakDBFS: -20,
                                                    referenceSPL: 94),
                       .failure(.notEnoughAudio))
        XCTAssertEqual(SoundLevelCalibration.offset(lzeq3s: -2, spreadDB: 0.1, peakDBFS: 0,
                                                    referenceSPL: 94),
                       .failure(.clipped(peakDBFS: 0)))
        XCTAssertEqual(SoundLevelCalibration.offset(lzeq3s: -80, spreadDB: 0.1, peakDBFS: -77,
                                                    referenceSPL: 94),
                       .failure(.tooQuiet(dbfs: -80)))
        XCTAssertEqual(SoundLevelCalibration.offset(lzeq3s: -30, spreadDB: 3, peakDBFS: -27,
                                                    referenceSPL: 94),
                       .failure(.unsteady(spreadDB: 3)))

        // A level that jumps inside the 3 s window is refused end to end.
        let m = SoundLevelMeter(sampleRate: 48000)!
        m.process(sine(-30, freq: 1000, seconds: 1.5))
        m.process(sine(-24, freq: 1000, seconds: 1.5))
        let r = m.reading
        guard case .failure(.unsteady) = SoundLevelCalibration.offset(
            lzeq3s: r.lzeq3s, spreadDB: r.lz3sSpreadDB, peakDBFS: r.recentPeakDBFS, referenceSPL: 94)
        else { return XCTFail("should refuse an unsteady tone") }
    }
}
