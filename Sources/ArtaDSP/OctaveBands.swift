import Foundation

/// A set of contiguous fractional-octave bands.
public struct OctaveBandSet: Equatable {
    /// Octave fraction denominator: 1 = octaves, 3 = thirds … 48.
    public let fraction: Int
    public let centers: [Double]
    public let lower: [Double]
    public let upper: [Double]

    public var count: Int { centers.count }
}

/// Fractional-octave banding for the RTA — band *energy*, the way an analyser's
/// banded RTA reads, so pink noise sits flat and white noise rises 3 dB/octave.
///
/// This is deliberately different from `Smoothing.fractionalOctave`, which
/// *averages* power per bin (right for smoothing a transfer function). An RTA band
/// is the total power that falls inside it.
public enum OctaveBands {

    /// Base-2 bands centred on 1 kHz (fc = 1000 · 2^(k/b)), edges at fc · 2^(±1/2b),
    /// keeping every band whose centre lies in [fMin, fMax] with 3% grace, so the
    /// nominal 20 Hz and 20 kHz third-octave bands (19.7 Hz / 20.2 kHz on the
    /// base-2 series) are kept — 31 thirds, 10 octaves, as on any analyser.
    public static func make(fraction: Int, fMin: Double = 20, fMax: Double = 20_000) -> OctaveBandSet {
        let b = Double(max(fraction, 1))
        let kLow = Int((b * log2(fMin * 0.97 / 1000)).rounded(.up))
        let kHigh = Int((b * log2(fMax * 1.03 / 1000)).rounded(.down))
        let half = pow(2.0, 1.0 / (2.0 * b))
        var c: [Double] = [], lo: [Double] = [], hi: [Double] = []
        if kLow <= kHigh {
            for k in kLow...kHigh {
                let fc = 1000 * pow(2.0, Double(k) / b)
                c.append(fc); lo.append(fc / half); hi.append(fc * half)
            }
        }
        return OctaveBandSet(fraction: max(fraction, 1), centers: c, lower: lo, upper: hi)
    }

    /// Band levels in dB from a one-sided power spectrum (bins 0…N/2 at `binHz`
    /// spacing), as produced by `RTASpectrum.processPower`.
    ///
    /// `enbwBins` is the analysis window's equivalent noise bandwidth in bins
    /// (`RTASpectrum.enbwBins`). Dividing by it makes a full-scale sine read 0 dB
    /// in its band — a windowed tone spreads its energy over ~1.5 Hann bins, and
    /// without the correction it would read +1.8 dB.
    ///
    /// Each bin is treated as covering ±½ bin around its centre with uniform
    /// power density, and contributes the fraction of itself that overlaps the
    /// band. That matters at low frequencies with fine banding, where bands are
    /// narrower than a bin: counting whole bins made any band that happened to
    /// hold a bin centre read its full power and its neighbours almost nothing —
    /// a comb of false spikes below ~100 Hz at 1/48 octave.
    public static func levelsDB(power: [Float], binHz: Double, bands: OctaveBandSet,
                                enbwBins: Float, floorDB: Float = -200) -> [Float] {
        guard power.count > 1, binHz > 0, bands.count > 0 else {
            return [Float](repeating: floorDB, count: bands.count)
        }
        let last = power.count - 1
        let norm = Double(max(enbwBins, 1e-6))
        var out = [Float](repeating: floorDB, count: bands.count)
        for j in 0..<bands.count {
            let lo = bands.lower[j] / binHz, hi = bands.upper[j] / binHz   // in bins
            let i0 = max(1, Int((lo - 0.5).rounded(.down)))
            let i1 = min(last, Int((hi + 0.5).rounded(.up)))
            guard i0 <= i1 else { continue }
            var sum: Double = 0
            for i in i0...i1 {
                let overlap = min(hi, Double(i) + 0.5) - max(lo, Double(i) - 0.5)
                if overlap > 0 { sum += Double(power[i]) * min(overlap, 1) }
            }
            let p = sum / norm
            out[j] = p > 0 ? max(Float(10 * log10(p)), floorDB) : floorDB
        }
        return out
    }

    /// Total level in dB of everything between fMin and fMax.
    public static func totalDB(power: [Float], binHz: Double, enbwBins: Float,
                               fMin: Double = 20, fMax: Double = 20_000,
                               floorDB: Float = -200) -> Float {
        guard power.count > 1, binHz > 0 else { return floorDB }
        let i0 = max(1, Int((fMin / binHz).rounded(.up)))
        let i1 = min(power.count - 1, Int((fMax / binHz).rounded(.down)))
        guard i0 <= i1 else { return floorDB }
        var sum: Double = 0
        for i in i0...i1 { sum += Double(power[i]) }
        let p = sum / Double(max(enbwBins, 1e-6))
        return p > 0 ? max(Float(10 * log10(p)), floorDB) : floorDB
    }
}
