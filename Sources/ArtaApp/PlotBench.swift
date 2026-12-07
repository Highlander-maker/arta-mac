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

        if let out = ProcessInfo.processInfo.environment["ARTA_LOUD_PNG"] {
            renderLoudness(to: out)
            return
        }
        if let dir = ProcessInfo.processInfo.environment["ARTA_PANELS_DIR"] {
            renderPanels(to: dir)
            return
        }
        if let out = ProcessInfo.processInfo.environment["ARTA_WINDOW_PNG"] {
            renderWindow(to: out)
            return
        }
        if let out = ProcessInfo.processInfo.environment["ARTA_RTA_PNG"] {
            renderRTA(to: out)
            return
        }
        if let out = ProcessInfo.processInfo.environment["ARTA_FR_PNG"] {
            renderFR(to: out)
            return
        }
        if let dir = ProcessInfo.processInfo.environment["ARTA_BURST_DIR"] {
            renderBursts(to: dir)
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

        print("RTA panel, 1400×720 @\(Int(renderScale))x (whole panel incl. meter + traces list)")
        for banding in [6, 24, 48] {
            let rta = RTA()
            rta.banding = banding
            rta.peakHoldEnabled = true
            rta.injectForPreview(power: fakeRoomPower(fft: 16384, fs: fs, seed: 7, ring: 14),
                                 binHz: fs / 16384, enbw: 1.5)
            rta.capture()
            rta.injectForPreview(power: fakeRoomPower(fft: 16384, fs: fs, seed: 11, ring: 9),
                                 binHz: fs / 16384, enbw: 1.5)
            fillWaterfall(rta, fs: fs)
            for waterfall in [false, true] {
                time("1/\(banding) oct, live + 1 capture + peak hold\(waterfall ? " + waterfall" : "")") {
                    let r = ImageRenderer(content: RTAPanelBody(
                        rta: rta, averaging: .constant(.fast), fftSize: .constant(16384), target: nil,
                        showTraces: .constant(false), showSettings: .constant(false), showTarget: .constant(true),
                        dbTop: .constant(-18), dbRange: .constant(72), showWaterfall: .constant(waterfall),
                        onRestart: {}, onLoadTarget: {})
                        .environment(\.rtaOffscreen, true)
                        .frame(width: 1400, height: 720))
                    r.scale = renderScale
                    _ = r.cgImage
                }
            }
        }

        print("Trial-delay drag step (sub + top, 64k FFT, Combine on)")
        let (bsub, btop) = fakeSubTop()
        var d = 0.0
        time("compute delayed curve + combined (off main thread)") {
            d += 0.01
            _ = TrialDelayModel.compute(.init(current: btop, partner: bsub, reference: bsub, smoothing: 6), delayMs: d)
        }
        let step = TrialDelayModel.compute(.init(current: btop, partner: bsub, reference: bsub, smoothing: 6), delayMs: 1.5)
        let moving = [step.display, step.combined].compactMap { $0 }
        time("redraw moving layer only (2 curves + phase), 1560×780 @1x") {
            let r = ImageRenderer(content: FRPlotLayer(
                curves: moving, drawsGrid: false, showPhase: true, unwrapPhase: false,
                fLow: 20, fHigh: 20_000, dbTop: 20, dbRange: 80, phaseBounds: .wrapped)
                .frame(width: 1560, height: 780))
            r.scale = 1
            _ = r.cgImage
        }
        time("redraw whole FR plot (grid + 3 curves + phase), 1560×780 @1x") {
            let r = ImageRenderer(content: FRPlotView(staticCurves: [bsub], movingCurves: moving, showPhase: true,
                                                      unwrapPhase: false, fLow: 20, fHigh: 20_000)
                .frame(width: 1560, height: 780))
            r.scale = 1
            _ = r.cgImage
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
    /// `ARTA_RENDER_SCALE=1` renders previews at 1x, to see what a non-Retina
    /// monitor shows; default 2 (Retina).
    static var renderScale: CGFloat {
        CGFloat(Double(ProcessInfo.processInfo.environment["ARTA_RENDER_SCALE"] ?? "") ?? 2)
    }

    /// 48 waterfall rows: a 2.5 kHz ring that blooms then dies away, and a
    /// low-mid that wanders, so the preview shows what the waterfall is for.
    static func fillWaterfall(_ rta: RTA, fs: Double) {
        for k in 0..<RTA.historyRows {
            let t = Double(k) / Double(RTA.historyRows - 1)
            let ring = 16 * exp(-pow((t - 0.35) / 0.18, 2))
            rta.injectForPreview(power: fakeRoomPower(fft: 16384, fs: fs, seed: 3 + Double(k), ring: ring)
                                    .map { $0 * Float(1 + 0.6 * sin(t * 9)) },
                                 binHz: fs / 16384, enbw: 1.5)
        }
    }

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

    /// A believable sub + top pair for FR previews: LR4 crossover at 90 Hz, box
    /// roll-offs, a couple of EQ-ish bumps, a floor bounce, and the sub arriving
    /// 2.2 ms after the top. Complex spectra, so trial delay and Combine work.
    static func fakeSubTop() -> (sub: FRCurve, top: FRCurve) {
        let fs = 48_000.0, fft = 65_536, bins = fft / 2 + 1
        let freqs = (0..<bins).map { Double($0) * fs / Double(fft) }
        typealias C = (re: Double, im: Double)
        func mul(_ a: C, _ b: C) -> C { (a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re) }
        func div(_ a: C, _ b: C) -> C {
            let d = b.re * b.re + b.im * b.im
            return ((a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d)
        }
        // 2nd-order sections at s = jω, normalised to the corner.
        func bw2(_ f: Double, _ fc: Double, highPass: Bool, q: Double = 0.7071) -> C {
            let w = f / fc
            let den: C = (1 - w * w, w / q)
            return div(highPass ? (-w * w, 0) : (1, 0), den)
        }
        func peak(_ f: Double, _ f0: Double, _ gainDB: Double, _ q: Double) -> C {
            let a = pow(10, gainDB / 40), w = f / f0
            return div((1 - w * w, w * a / q), (1 - w * w, w / (a * q)))
        }
        func delay(_ f: Double, _ t: Double) -> C { (cos(-2 * .pi * f * t), sin(-2 * .pi * f * t)) }
        func curve(_ name: String, _ color: Color, arrival: Double, _ h: (Double) -> C) -> FRCurve {
            var re = [Float](repeating: 0, count: bins), im = re
            for i in 1..<bins {
                var v = h(freqs[i])
                v = mul(v, delay(freqs[i], arrival))
                // floor bounce: −9 dB, 1.6 ms late
                let b = mul(v, delay(freqs[i], 0.0016))
                v = (v.re + 0.35 * b.re, v.im + 0.35 * b.im)
                re[i] = Float(v.re * 0.05); im[i] = Float(v.im * 0.05)
            }
            let mags = Smoothing.powerToDB(Smoothing.fractionalOctave(
                power: Summation.power(re: re, im: im), sampleRate: fs, fftSize: fft, n: 6))
            let phase = Summation.smoothedPhaseDegrees(re: re, im: im, frequencies: freqs, removingDelay: arrival,
                                                       sampleRate: fs, fftSize: fft, n: 6)
            var c = FRCurve(name: name, frequencies: freqs, magnitudesDB: mags, color: color,
                            phaseDegrees: phase, hRe: re, hIm: im, sampleRate: fs, fftSize: fft)
            c.arrivalSeconds = arrival
            return c
        }
        let sub = curve("Sub", PlotStyle.overlayPalette[0], arrival: 0.0142) { f in
            mul(mul(mul(bw2(f, 90, highPass: false), bw2(f, 90, highPass: false)), bw2(f, 28, highPass: true)),
                peak(f, 55, 3, 1.2))
        }
        let top = curve("Current", PlotStyle.trace, arrival: 0.0120) { f in
            var h = mul(bw2(f, 90, highPass: true), bw2(f, 90, highPass: true))
            h = mul(h, bw2(f, 60, highPass: true, q: 0.9))
            h = mul(h, bw2(f, 19_000, highPass: false))
            h = mul(h, peak(f, 2_600, 3.5, 2.2))
            h = mul(h, peak(f, 420, -3, 1.4))
            return mul(h, peak(f, 9_000, -2.5, 1.0))
        }
        return (sub, top)
    }

    /// `ARTA_FR_PNG=/path smARTA --bench-plots`: the FR plot with the sub/top pair,
    /// trial delay `ARTA_FR_DELAY` ms (default 2.2) and the combined sum.
    static func renderFR(to out: String) {
        let (sub, top) = fakeSubTop()
        let delayMs = Double(ProcessInfo.processInfo.environment["ARTA_FR_DELAY"] ?? "") ?? -2.2
        let env = ProcessInfo.processInfo.environment
        let trim = TrialDelayModel.Trim(delayMs: delayMs, gainDB: Double(env["ARTA_FR_GAIN"] ?? "") ?? 0,
                                        inverted: env["ARTA_FR_FLIP"] == "1")
        let r = TrialDelayModel.compute(.init(current: top, partner: sub, reference: sub, smoothing: 6), trim: trim)
        let moving = [r.display, r.combined].compactMap { $0 }
        let unwrap = ProcessInfo.processInfo.environment["ARTA_FR_UNWRAP"] == "1"
        // Same fit as the app's first view: ±18 dB round the median level.
        let view = FRPlotView(staticCurves: [sub], movingCurves: moving, showPhase: true, unwrapPhase: unwrap,
                              fLow: FRPlotView.fullLow, fHigh: FRPlotView.fullHigh, dbTop: -9, dbRange: 36,
                              phaseCaption: "Phase  ·  ref: Sub arrival")
            .environment(\.displayScale, renderScale)
            .frame(width: 1560, height: 780)
            .padding(8)
            .background(Theme.void)
        let renderer = ImageRenderer(content: view)
        renderer.scale = renderScale
        if let cg = renderer.cgImage {
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: out))
        }
    }

    /// `ARTA_LOUD_PNG=/path smARTA --bench-plots`: the loudness tab with a
    /// made-up 15 minutes of show, for layout review without audio.
    static func renderLoudness(to out: String) {
        let monitor = LoudnessMonitor()
        let offset = 124.0
        let now = Date()
        var history: [LoudnessMonitor.HistoryPoint] = []
        for i in 0..<900 {
            let t = Double(i)
            let creep = t / 900 * 2.5                       // level creep through the set
            let s = -24.5 + creep + 1.6 * sin(t / 23) + 0.8 * sin(t / 7.3)
            let a = s + (100 - (-23)) - offset + 0.6 * sin(t / 5.1)
            // ARTA_LOUD_QUIET: a quiet room, to check the off-scale note.
            let quiet = ProcessInfo.processInfo.environment["ARTA_LOUD_QUIET"] == nil ? 0.0 : 45.0
            history.append(.init(time: now.addingTimeInterval(t - 900), shortTerm: s, laeq1s: a - quiet))
        }
        let mic = SoundLevelMeter.Reading(
            laeq1s: -24.1, lceq1s: -12.6, laeqShort: -24.6, shortCoveredSeconds: 60,
            laeqLong: -25.3, lceqLong: -14.1, longCoveredSeconds: 900,
            laeqTotal: -26.0, lceqTotal: -14.9, totalSeconds: 2722,
            lzeq3s: -11.0, lz3sSpreadDB: 4.2, recentPeakDBFS: -9.5)
        let snap = LoudnessSnapshot(
            momentary: -20.8, shortTerm: -22.1, integrated: -23.4, range: 7.2,
            maxMomentary: -15.9, maxShortTerm: -18.7, integratedSeconds: 2722,
            truePeakMax: [-2.1, -2.4], truePeakRecent: [-6, -6.3], programPeakDBFS: -6,
            mic: mic, sampleRate: 48000, isIntegrating: true)
        monitor.injectForPreview(snap, history: history, offset: offset)
        let view = LoudnessPanelBody(monitor: monitor)
            .environment(\.rtaOffscreen, true)
            .environment(\.displayScale, renderScale)
            .padding(8)
            .background(Color(white: 0.1))
            .frame(width: Double(ProcessInfo.processInfo.environment["ARTA_LOUD_WIDTH"] ?? "") ?? 1400,
                   height: Double(ProcessInfo.processInfo.environment["ARTA_LOUD_HEIGHT"] ?? "") ?? 720)
        let r = ImageRenderer(content: view)
        r.scale = renderScale
        if let cg = r.cgImage {
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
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
        fillWaterfall(rta, fs: fs)
        rta.injectForPreview(power: fakeRoomPower(fft: fft, fs: fs, seed: 11, ring: 9), binHz: binHz, enbw: 1.5)
        let view = RTAPanelBody(
            rta: rta, averaging: .constant(.fast), fftSize: .constant(fft), target: nil,
            showTraces: .constant(true), showSettings: .constant(false), showTarget: .constant(true),
            dbTop: .constant(-18), dbRange: .constant(72), showWaterfall: .constant(true),
                onRestart: {}, onLoadTarget: {})
            .environment(\.rtaOffscreen, true)
            .environment(\.displayScale, renderScale)
            .frame(width: 1400, height: 720)
            .padding(8)
            .background(Theme.void)
        let r = ImageRenderer(content: view)
        r.scale = renderScale
        if let cg = r.cgImage {
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: out))
        }
    }
}

extension PlotBench {
    /// `ARTA_WINDOW_PNG=/path smARTA --bench-plots`: the detail side of the main
    /// window (top bar, RTA tab, status bar) for design review. The settings
    /// sidebar is an AppKit Form, which ImageRenderer can't draw, so it's left out.
    static func renderWindow(to out: String) {
        let fs = 48_000.0, fft = 16384, binHz = fs / Double(fft)
        let rta = RTA()
        rta.banding = 48
        rta.peakHoldEnabled = true
        rta.injectForPreview(power: fakeRoomPower(fft: fft, fs: fs, seed: 7, ring: 14), binHz: binHz, enbw: 1.5)
        rta.capture()
        fillWaterfall(rta, fs: fs)
        rta.injectForPreview(power: fakeRoomPower(fft: fft, fs: fs, seed: 11, ring: 9), binHz: binHz, enbw: 1.5)
        let view = VStack(spacing: 0) {
            HStack(spacing: 18) {
                Wordmark()
                SmartaTabBar(selection: .constant(.rta))
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Text("DELAY").font(.system(size: 9, weight: .semibold)).foregroundColor(Theme.inkDim)
                    Text("4.94 ms").font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.ink)
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Theme.panelRaised))
                .overlay(Capsule().strokeBorder(Theme.edge, lineWidth: 1))
            }
            .padding(.horizontal, 14).frame(height: 44).background(Theme.panel)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            RTAPanelBody(
                rta: rta, averaging: .constant(.fast), fftSize: .constant(fft), target: nil,
                showTraces: .constant(true), showSettings: .constant(false), showTarget: .constant(true),
                dbTop: .constant(-18), dbRange: .constant(72), showWaterfall: .constant(true),
                onRestart: {}, onLoadTarget: {})
                .padding(10)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack {
                Text("RTA running · In 1 · 48 kHz").font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.inkDim)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 6).background(Theme.panel)
        }
        .background(Theme.void)
        .environment(\.rtaOffscreen, true)
        .environment(\.displayScale, renderScale)
        .environment(\.colorScheme, .dark)
        .frame(width: 1500, height: 860)
        let r = ImageRenderer(content: view)
        r.scale = renderScale
        if let cg = r.cgImage {
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: out))
        }
    }
}

extension PlotBench {
    /// `ARTA_PANELS_DIR=/dir smARTA --bench-plots`: the FR and IR tabs with a
    /// synthetic sub-then-top pair, for design review (fr.png, ir.png).
    static func renderPanels(to dir: String) {
        let fs = 48_000.0
        func ir(arrival: Int, lowHz: Double, highHz: Double, seed: Double) -> [Float] {
            var h = [Float](repeating: 0, count: 24_000)
            for n in 0..<(h.count - arrival) {
                let t = Double(n)
                var v = 0.9 * exp(-t / 28) * cos(2 * .pi * t * highHz / fs)
                v += 0.6 * exp(-t / 260) * sin(2 * .pi * t * lowHz / fs + seed)
                if n == 0 { v += 1 }
                h[arrival + n] = Float(v)
            }
            for (d, a) in [(1100, 0.28), (2650, 0.16), (4300, 0.09)] where arrival + d < h.count {
                h[arrival + d] += Float(a)
            }
            return h
        }
        let m = AppModel(preview: true)
        m.smoothing = 6
        m.showPhase = true
        m.loadPreviewIR(ir(arrival: 300, lowHz: 55, highHz: 400, seed: 0.3),
                        sampleRate: fs, gateStart: 280, gateLength: 9_600)
        m.setCurrentAsOverlay()
        if let first = m.overlays.first { m.renameOverlay(first.id, to: "Tops, FOH") }
        m.freezeIR()
        m.loadPreviewIR(ir(arrival: 395, lowHz: 120, highHz: 2_500, seed: 1.1),
                        sampleRate: fs, gateStart: 375, gateLength: 9_600)
        m.trial.delayMs = -1.95
        m.showCombined = true

        func write<V: View>(_ v: V, _ name: String, _ w: CGFloat, _ h: CGFloat) {
            let view = v
                .environmentObject(m)
                .environmentObject(m.viewport)
                .environment(\.rtaOffscreen, true)
                .environment(\.displayScale, renderScale)
                .environment(\.colorScheme, .dark)
                .frame(width: w, height: h)
                .background(Theme.void)
            let r = ImageRenderer(content: view)
            r.scale = renderScale
            if let cg = r.cgImage {
                try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
        }
        write(FRPanel(), "fr.png", 1400, 820)
        write(IRPanel(), "ir.png", 1400, 620)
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
