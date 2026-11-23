import SwiftUI
import AppKit
import ArtaDSP

/// `smARTA --bench-plots`: renders the FR plot offscreen with realistic data
/// (65536-point FFT → 32769 bins) and prints per-frame timings, so UI speed
/// changes are measured rather than guessed. Not reachable from the UI.
@MainActor
enum PlotBench {
    static func run() {
        let fs = 48_000.0, fft = 65_536, bins = fft / 2 + 1
        let freqs = (0..<bins).map { Double($0) * fs / Double(fft) }
        func curve(_ name: String, _ seed: Double, _ color: Color) -> FRCurve {
            var mags = [Float](repeating: 0, count: bins)
            var phase = [Float](repeating: 0, count: bins)
            var re = [Float](repeating: 0, count: bins), im = re
            for i in 0..<bins {
                let f = max(freqs[i], 1)
                mags[i] = Float(-30 + 6 * sin(log10(f) * 7 + seed) + 3 * sin(Double(i) * 0.37 + seed))
                phase[i] = Float(fmod(f * 0.0021 + seed * 40, 360) - 180)
                let a = pow(10, Double(mags[i]) / 20), p = Double(phase[i]) * .pi / 180
                re[i] = Float(a * cos(p)); im[i] = Float(a * sin(p))
            }
            return FRCurve(name: name, frequencies: freqs, magnitudesDB: mags, color: color,
                           phaseDegrees: phase, hRe: re, hIm: im, sampleRate: fs, fftSize: fft)
        }
        let curves = [curve("Overlay", 1, PlotStyle.overlayPalette[0]),
                      curve("Overlay 2", 2, PlotStyle.overlayPalette[1]),
                      curve("Current", 0, PlotStyle.trace)]

        func time(_ label: String, _ n: Int = 20, _ body: () -> Void) {
            body() // warm-up
            let t0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<n { body() }
            let ms = (CFAbsoluteTimeGetCurrent() - t0) / Double(n) * 1000
            print(String(format: "  %-44@ %8.2f ms/frame", label as NSString, ms))
        }
        func render<V: View>(_ v: V) {
            let r = ImageRenderer(content: v.frame(width: 1400, height: 700))
            r.scale = 2
            _ = r.cgImage
        }

        if let out = ProcessInfo.processInfo.environment["ARTA_RTA_PNG"] {
            renderRTA(to: out)
            return
        }
        if let out = ProcessInfo.processInfo.environment["ARTA_BENCH_PNG"] {
            let r = ImageRenderer(content: FRPlotView(curves: curves, showPhase: true)
                .frame(width: 1400, height: 700))
            if let cg = r.cgImage {
                let rep = NSBitmapImageRep(cgImage: cg)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            return
        }

        print("FR plot, 3 curves × \(bins) bins, 1400×700 @2x")
        time("magnitude only") { render(FRPlotView(curves: curves)) }
        time("magnitude + phase (wrapped)") { render(FRPlotView(curves: curves, showPhase: true)) }
        time("magnitude + phase (unwrapped)") {
            render(FRPlotView(curves: curves, showPhase: true, unwrapPhase: true))
        }
        time("hover crosshair layer only") {
            render(FRCursorLayerBench.view(curves: curves))
        }

        let cur = curves[2], other = curves[0]
        print("Derived curves (per evaluation)")
        time("trial-delay curve") {
            let s = Summation.delayed(hRe: cur.hRe, hIm: cur.hIm, frequencies: cur.frequencies, seconds: 0.001)
            _ = Summation.phaseDegrees(re: s.re, im: s.im, frequencies: cur.frequencies, removingDelay: 0)
        }
        time("combined curve (sum + 1/6 smoothing)") {
            let s = Summation.delayed(hRe: cur.hRe, hIm: cur.hIm, frequencies: cur.frequencies, seconds: 0.001)
            if let sum = Summation.sum(aRe: other.hRe, aIm: other.hIm, bRe: s.re, bIm: s.im) {
                _ = Smoothing.fractionalOctave(power: Summation.power(re: sum.re, im: sum.im),
                                               sampleRate: fs, fftSize: fft, n: 6)
                _ = Summation.phaseDegrees(re: sum.re, im: sum.im, frequencies: cur.frequencies, removingDelay: 0)
            }
        }
    }
}

extension PlotBench {
    /// A believable room spectrum: pink-ish slope, a low-mid bump, a 2.5 kHz
    /// resonance, HF roll-off, a little per-bin jitter.
    static func fakeRoomPower(fft: Int, fs: Double, seed: Double, ring: Double) -> [Float] {
        let bins = fft / 2 + 1
        var rng = seed
        return (0..<bins).map { i in
            let f = max(Double(i) * fs / Double(fft), 1)
            var db = -38 - 10 * log10(f / 100)                      // pink: −3 dB/oct per bin
            db += 7 * exp(-pow(log2(f / 160), 2) / 0.5)             // low-mid bump
            db += ring * exp(-pow(log2(f / 2500), 2) / 0.01)        // resonance
            db -= f > 12_000 ? 18 * log2(f / 12_000) : 0            // HF roll-off
            db -= f < 40 ? 24 * log2(40 / f) : 0                    // LF roll-off
            rng = (rng * 9301 + 49297).truncatingRemainder(dividingBy: 233280)
            db += (rng / 233280 - 0.5) * 3
            return Float(pow(10, db / 10))
        }
    }

    static func renderRTA(to out: String) {
        let fs = 48_000.0, fft = 16384, binHz = fs / Double(fft)
        let banding = Int(ProcessInfo.processInfo.environment["ARTA_RTA_BANDING"] ?? "") ?? 48
        let rta = RTA()
        rta.banding = banding
        rta.peakHoldEnabled = true
        rta.injectForPreview(power: fakeRoomPower(fft: fft, fs: fs, seed: 7, ring: 14), binHz: binHz, enbw: 1.5)
        rta.capture()
        rta.injectForPreview(power: fakeRoomPower(fft: fft, fs: fs, seed: 3, ring: 4).map { $0 * 1.6 },
                             binHz: binHz, enbw: 1.5)
        rta.injectForPreview(power: fakeRoomPower(fft: fft, fs: fs, seed: 11, ring: 9), binHz: binHz, enbw: 1.5)
        let view = RTAPanelBody(
            rta: rta, averaging: .constant(.fast), fftSize: .constant(fft), target: nil,
            showTraces: .constant(true), showSettings: .constant(false), showTarget: .constant(true),
            dbTop: .constant(-18), dbRange: .constant(72), onRestart: {}, onLoadTarget: {})
            .environment(\.rtaOffscreen, true)
            .frame(width: 1400, height: 720)
            .padding(8)
            .background(Color(white: 0.93))
        let r = ImageRenderer(content: view)
        r.scale = 2
        if let cg = r.cgImage {
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: out))
        }
    }
}

/// What one mouse-move over the plot costs to redraw: now only the overlay
/// Canvas (crosshair + readout); the Equatable curve layer is skipped.
@MainActor
enum FRCursorLayerBench {
    static func view(curves: [FRCurve]) -> some View {
        Canvas { context, size in
            var p = Path()
            p.move(to: CGPoint(x: size.width / 2, y: 0))
            p.addLine(to: CGPoint(x: size.width / 2, y: size.height))
            context.stroke(p, with: .color(PlotStyle.cursor), lineWidth: 1)
            context.draw(Text("1.23 kHz  -31.4 dB").font(PlotStyle.readoutFont)
                .foregroundColor(.white), at: CGPoint(x: size.width / 2 + 8, y: 12), anchor: .leading)
        }
    }
}
