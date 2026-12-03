import AppKit
import SwiftUI
import ArtaDSP

/// `ARTA_BURST_DIR=/dir smARTA --bench-plots`: renders the Tone Burst plot exactly
/// as the app draws it, for simulated sub / top captures, plus a JSON of the
/// readouts the panel would show. Used for teaching diagrams (2 Dec 2026).
///
/// The captures go through the same steps as `MeasurementEngine.measureBurst()`:
/// the real shaped burst from `SignalGenerator`, arrival located by
/// `Analysis.burstArrivalIndex` (envelope peak), zeroed on a loop reference, the
/// same windowing and envelopes, Δ from `Analysis.burstArrivalDeltaSeconds`.
/// Only the room and the loudspeakers are simulated: an LR4 crossover at 90 Hz,
/// 2.2 ms of distance between them, one reflection and a little noise.
extension PlotBench {
    private struct Biquad {
        var b0, b1, b2, a1, a2: Double
        static func lowPass(_ f: Double, q: Double, fs: Double) -> Biquad {
            let w = 2 * Double.pi * f / fs, c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
            return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0,
                          a1: -2 * c / a0, a2: (1 - al) / a0)
        }
        static func highPass(_ f: Double, q: Double, fs: Double) -> Biquad {
            let w = 2 * Double.pi * f / fs, c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
            return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0,
                          a1: -2 * c / a0, a2: (1 - al) / a0)
        }
        func run(_ x: [Double]) -> [Double] {
            var y = [Double](repeating: 0, count: x.count)
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            for i in x.indices {
                let v = b0 * x[i] + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = x[i]; y2 = y1; y1 = v; y[i] = v
            }
            return y
        }
    }

    private struct Source {
        var filters: [Biquad]
        var delayMs: Double
        var gain: Double
    }

    static func renderBursts(to dir: String) {
        let fs = 48_000.0, xo = 90.0
        let bw = 1 / 2.0.squareRoot()
        let lr4lp = [Biquad.lowPass(xo, q: bw, fs: fs), Biquad.lowPass(xo, q: bw, fs: fs)]
        let lr4hp = [Biquad.highPass(xo, q: bw, fs: fs), Biquad.highPass(xo, q: bw, fs: fs)]
        // A clean LR4 pair (a well-set processor preset): the sub 2.2 ms further away
        // than the top and 0.9 dB quieter. No box roll-offs, so lining up the burst
        // centres also lines up the phase, and the textbook results come out.
        let sub = Source(filters: lr4lp, delayMs: 14.2, gain: 0.9)
        let top = Source(filters: lr4hp, delayMs: 12.0, gain: 1.0)
        let period = 1000 / xo

        struct Shot { var name: String; var cycles: Int; var parts: [(Source, Double, Double)]; var windowMs: Double? = nil }
        // (source, extra delay ms, polarity)
        func shot(_ name: String, cycles: Int = 5, windowMs: Double? = nil,
                  _ parts: [(Source, Double, Double)]) -> Shot {
            Shot(name: name, cycles: cycles, parts: parts, windowMs: windowMs)
        }

        var seed: UInt64 = 0x5EED
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed >> 11) % 2_000_001) / 1_000_000 - 1
        }

        func capture(_ s: Shot) -> BurstResult? {
            let stim = SignalGenerator.shapedToneBurst(frequency: xo, cycles: s.cycles, sampleRate: fs,
                                                       amplitude: 0.5, envelope: .gaussian)
            let onset = Int(0.1 * fs)
            let total = onset + stim.count + Int(0.45 * fs)
            var drive = [Double](repeating: 0, count: total)
            for (i, v) in stim.enumerated() { drive[onset + i] = Double(v) }
            var mic = [Double](repeating: 0, count: total)
            for (src, extraMs, pol) in s.parts {
                var y = drive
                for f in src.filters { y = f.run(y) }
                // Direct sound plus one reflection 9 ms later at −9 dB.
                for (pathMs, g) in [(0.0, 1.0), (9.0, 0.35)] {
                    let d = Int(((src.delayMs + extraMs + pathMs) / 1000 * fs).rounded())
                    for i in 0..<(total - d) { mic[i + d] += y[i] * src.gain * pol * g * 0.6 }
                }
            }
            let captured = mic.map { Float($0 + 0.00025 * noise()) }

            // From here on: the app's own steps (measureBurst()).
            let burstLen = stim.count
            guard let arrivalAbs = Analysis.burstArrivalIndex(
                in: captured, scheduledOnsetSample: onset, burstLengthSamples: burstLen,
                sampleRate: fs, frequency: xo) else { return nil }
            let tail = max(0.12, 1.5 * Double(burstLen) / fs)
            let leadPad = min(arrivalAbs, Int(0.002 * fs))
            let start = arrivalAbs - leadPad
            let len = s.windowMs.map { Int($0 / 1000 * fs) } ?? (leadPad + burstLen + Int(tail * fs))
            let end = min(captured.count, start + len)
            let response = Array(captured[start..<end])
            let peak = captured.reduce(Float(0)) { max($0, abs($1)) }
            let respEnv = Analysis.analyticEnvelope(response)
            return BurstResult(
                frequency: xo, cycles: s.cycles, sampleRate: fs, stimulus: stim, response: response,
                stimulusEnvelope: Analysis.analyticEnvelope(stim), responseEnvelope: respEnv,
                burstLengthSamples: burstLen, arrivalSample: leadPad,
                arrivalOffsetSamples: arrivalAbs - onset,   // loop reference = the exact send
                timingReference: .loopReference,
                capturedPeakDBFS: 20 * log10(max(peak, 1e-10)),
                responseEnvelopePeak: respEnv.max() ?? 0)
        }

        // Top alone is the frozen reference; the sub's Δ against it is the delay to
        // put on the top. Then the three ways "both together" can come out.
        guard let topRef = capture(shot("top", [(top, 0, 1)])) else { return }
        guard let subAlone = capture(shot("sub", [(sub, 0, 1)])) else { return }
        let delta = Analysis.burstArrivalDeltaSeconds(
            referenceOffsetSamples: topRef.arrivalOffsetSamples ?? 0, referenceSampleRate: fs,
            currentOffsetSamples: subAlone.arrivalOffsetSamples ?? 0, currentSampleRate: fs) * 1000
        let shots: [Shot] = [
            shot("top_delayed", [(top, delta, 1)]),
            shot("both_aligned", [(top, delta, 1), (sub, 0, 1)]),
            shot("both_cycle_late", [(top, delta, 1), (sub, period, 1)]),
            shot("both_flipped", [(top, delta, 1), (sub, 0, -1)]),
            shot("cycles_2", cycles: 2, windowMs: 260, [(sub, 0, 1)]),
            shot("cycles_5", cycles: 5, windowMs: 260, [(sub, 0, 1)]),
            shot("cycles_10", cycles: 10, windowMs: 260, [(sub, 0, 1)]),
        ]
        var results: [(String, BurstResult)] = [("top", topRef), ("sub", subAlone)]
        for s in shots { if let r = capture(s) { results.append((s.name, r)) } }

        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var json: [String: [String: Any]] = [:]
        for (name, r) in results {
            for db in [true, false] {
                let view = BurstPlotView(result: r, dbScale: db)
                    .frame(width: 900, height: 300)
                    .background(Color(white: 0.11))
                let ir = ImageRenderer(content: view)
                ir.scale = 2
                if let cg = ir.cgImage {
                    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: dir + "/\(name)\(db ? "" : "_lin").png"))
                }
            }
            let env = r.responseEnvelope
            let peakIdx = env.indices.max { env[$0] < env[$1] } ?? 0
            let ringIdx = r.arrivalSample + 2 * r.burstLengthSamples
            let ring = ringIdx < env.count
                ? 20 * log10(max(Double(env[ringIdx]), 1e-9) / max(Double(r.responseEnvelopePeak), 1e-9)) : .nan
            let d = Analysis.burstArrivalDeltaSeconds(
                referenceOffsetSamples: topRef.arrivalOffsetSamples ?? 0, referenceSampleRate: fs,
                currentOffsetSamples: r.arrivalOffsetSamples ?? 0, currentSampleRate: fs) * 1000
            let n = Double(max(r.response.count - 1, 1))
            json[name] = [
                "f0": r.frequency, "cycles": r.cycles,
                "burstMs": Double(r.burstLengthSamples) / fs * 1000,
                "peakDBFS": Double(r.capturedPeakDBFS), "ringOutDB": ring,
                "deltaMs": d, "windowMs": Double(r.response.count) / fs * 1000,
                "xArrival": Double(r.arrivalSample) / n, "xPeak": Double(peakIdx) / n,
                "xEnd": Double(r.arrivalSample + r.burstLengthSamples) / n,
            ]
            print(String(format: "%-16@ peak %6.1f dBFS  Δ %+6.2f ms  ring-out %5.1f dB",
                         name as NSString, r.capturedPeakDBFS, d, ring))
        }
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: dir + "/readouts.json"))
        }
    }
}
