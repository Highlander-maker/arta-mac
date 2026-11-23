import XCTest
@testable import ArtaDSP

final class OctaveBandsTests: XCTestCase {

    func testThirdOctaveSetIsContiguousAndIncludes1k() {
        let set = OctaveBands.make(fraction: 3)
        XCTAssertEqual(set.count, 31)            // 20 Hz … 20 kHz in thirds
        XCTAssertTrue(set.centers.contains { abs($0 - 1000) < 1e-9 })
        XCTAssertEqual(OctaveBands.make(fraction: 1).count, 10)  // 31.25 Hz … 16 kHz
        for i in 0..<(set.count - 1) {
            XCTAssertEqual(set.upper[i], set.lower[i + 1], accuracy: 1e-9)
        }
    }

    private func spectrum(_ signal: (Int) -> Float, fft: Int = 16384, fs: Double = 48_000)
        -> (power: [Float], rta: RTASpectrum) {
        let rta = RTASpectrum(fftSize: fft, sampleRate: fs, hopSeconds: 0.04, averaging: .off)!
        let frame = (0..<fft).map(signal)
        return (rta.processPower(frame: frame), rta)
    }

    func testFullScaleSineReadsZeroDBInItsBand() {
        let fs = 48_000.0, f = 1000.0
        let (power, rta) = spectrum { Float(sin(2 * .pi * f * Double($0) / fs)) }
        let set = OctaveBands.make(fraction: 3)
        let levels = OctaveBands.levelsDB(power: power, binHz: fs / 16384, bands: set,
                                          enbwBins: rta.enbwBins)
        let j = set.centers.firstIndex { abs($0 - 1000) < 1e-9 }!
        XCTAssertEqual(levels[j], 0, accuracy: 0.3)
        XCTAssertLessThan(levels[j - 2], -40)    // energy stays in its own band
        XCTAssertEqual(OctaveBands.totalDB(power: power, binHz: fs / 16384, enbwBins: rta.enbwBins),
                       0, accuracy: 0.3)
    }

    func testHannENBWIsOnePointFive() {
        let rta = RTASpectrum(fftSize: 8192, sampleRate: 48_000, hopSeconds: 0.04)!
        XCTAssertEqual(rta.enbwBins, 1.5, accuracy: 0.01)
    }

    func testWhiteNoiseRisesAboutThreeDBPerOctave() {
        var g = SystemRandomNumberGenerator()
        var acc = [Float]()
        var rtaRef: RTASpectrum?
        // Average several frames so the per-band estimate is steady.
        for _ in 0..<16 {
            let (p, rta) = spectrum { _ in Float.random(in: -0.5...0.5, using: &g) }
            rtaRef = rta
            acc = acc.isEmpty ? p : zip(acc, p).map { $0 + $1 }
        }
        let power = acc.map { $0 / 16 }
        let set = OctaveBands.make(fraction: 1)
        let levels = OctaveBands.levelsDB(power: power, binHz: 48_000.0 / 16384, bands: set,
                                          enbwBins: rtaRef!.enbwBins)
        let j1k = set.centers.firstIndex { abs($0 - 1000) < 1e-9 }!
        XCTAssertEqual(levels[j1k + 1] - levels[j1k], 3.01, accuracy: 0.6)
        XCTAssertEqual(levels[j1k + 2] - levels[j1k + 1], 3.01, accuracy: 0.6)
    }

    func testProcessStillMatchesPowerPathWhenUnsmoothed() {
        let rta = RTASpectrum(fftSize: 4096, sampleRate: 48_000, hopSeconds: 0.04,
                              smoothing: 0, averaging: .off)!
        let frame = (0..<4096).map { Float(sin(Double($0) * 0.3)) * 0.5 }
        let db = rta.process(frame: frame)
        let p = rta.processPower(frame: frame)
        XCTAssertEqual(db[200], Float(10 * log10(Double(p[200]))), accuracy: 0.01)
    }

    /// A flat power spectrum must give band levels that only ever rise with
    /// frequency (wider bands hold more) — no comb of spikes where sub-bin-wide
    /// low-frequency bands do or don't catch a bin centre.
    func testFineBandingHasNoLowFrequencyComb() {
        let power = [Float](repeating: 1e-6, count: 8193)
        let set = OctaveBands.make(fraction: 48)
        let levels = OctaveBands.levelsDB(power: power, binHz: 48_000.0 / 16384, bands: set, enbwBins: 1.5)
        for i in 1..<levels.count {
            XCTAssertGreaterThanOrEqual(levels[i], levels[i - 1] - 0.001, "band \(i) at \(set.centers[i]) Hz")
        }
    }
}
