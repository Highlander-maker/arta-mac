import SwiftUI
import ArtaDSP

// MARK: - Shared plot styling
//
// The plot surface is deliberately the same dark charcoal in both system
// themes — like a scope screen or SMAART's graph area — so traces keep the
// same contrast and colour identity everywhere. Window chrome stays native.

enum PlotStyle {
    static let background = Color(red: 0.075, green: 0.085, blue: 0.10)
    static let border = Color.white.opacity(0.10)
    static let gridMinor = Color.white.opacity(0.07)
    static let gridMajor = Color.white.opacity(0.16)
    static let label = Color(white: 0.62)
    static let trace = Color(red: 1.00, green: 0.69, blue: 0.18)   // amber
    static let phase = Color(red: 0.30, green: 0.78, blue: 0.95)   // cyan
    /// Target: orange, drawn dashed (Open Sound Meter's convention).
    static let target = Color(red: 1.00, green: 0.56, blue: 0.22)
    /// Vector sum: red, like Open Sound Meter's, so the answer reads over both sources.
    static let combined = Color(red: 1.00, green: 0.27, blue: 0.32)
    static let cursor = Color(white: 0.9).opacity(0.65)
    static let gateFill = Color(red: 1.00, green: 0.72, blue: 0.20).opacity(0.07)
    /// Crisp, well-separated overlay colours (mint, sky, violet, pink, yellow, cyan).
    static let overlayPalette: [Color] = [
        Color(red: 0.40, green: 0.90, blue: 0.62),
        Color(red: 0.38, green: 0.66, blue: 1.00),
        Color(red: 0.76, green: 0.52, blue: 1.00),
        Color(red: 1.00, green: 0.45, blue: 0.70),
        Color(red: 0.98, green: 0.88, blue: 0.30),
        Color(red: 0.20, green: 0.84, blue: 0.94),
    ]

    static func panel<V: View>(_ content: V) -> some View {
        content
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(border, lineWidth: 1))
    }

    static let labelFont = Font.system(size: 9, weight: .medium, design: .monospaced)
    static let readoutFont = Font.system(size: 11, weight: .semibold, design: .monospaced)
}

// MARK: - Frequency response plot (log-frequency, dB magnitude, optional phase)
//
// Laid out like an analyser's transfer-function view: phase in its own strip
// above the magnitude, both on the same frequency axis, so neither tangles with
// the other. Every grid line and label sits on whole pixels (`Crisp`).
//
// Layers, for speed:
//  • a static `FRPlotLayer` — grid, wells and the overlays, which don't move
//    while you drag the trial delay;
//  • a moving `FRPlotLayer` — the delayed live curve and the predicted sum.
//    Both are Equatable, so a drag redraws two curves, not the whole plot;
//  • a cheap overlay Canvas — legend, hover crosshair and right-drag band.

/// Where everything sits inside the FR panel: an optional phase strip on top,
/// the magnitude well below, label margins round both.
struct FRLayout {
    let mag: CGRect
    let phase: CGRect?
    static let left: CGFloat = 44, right: CGFloat = 12, top: CGFloat = 10, bottom: CGFloat = 22
    static let gap: CGFloat = 14
    /// Share of the plot height the phase strip takes.
    static let phaseShare: CGFloat = 0.46

    init(size: CGSize, showPhase: Bool, crisp c: Crisp) {
        let inner = CGRect(x: Self.left, y: Self.top,
                           width: max(size.width - Self.left - Self.right, 10),
                           height: max(size.height - Self.top - Self.bottom, 10))
        if showPhase {
            let ph = ((inner.height - Self.gap) * Self.phaseShare).rounded()
            phase = c.rect(CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: ph))
            mag = c.rect(CGRect(x: inner.minX, y: inner.minY + ph + Self.gap,
                                width: inner.width, height: inner.height - ph - Self.gap))
        } else {
            phase = nil
            mag = c.rect(inner)
        }
    }

    /// Small pane title on a dark chip, top-right of a well.
    static func caption(_ s: String, in r: CGRect, _ context: GraphicsContext, _ c: Crisp) {
        let t = context.resolve(Text(s).font(.system(size: 9, weight: .bold)).foregroundColor(RTAStyle.dim))
        let size = t.measure(in: CGSize(width: 300, height: 30))
        let box = c.rect(CGRect(x: r.maxX - size.width - 18, y: r.minY + 6, width: size.width + 10, height: size.height + 4))
        context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(RTAStyle.plotBG.opacity(0.92)))
        let base = t.firstBaseline(in: size)
        context.draw(t, at: CGPoint(x: box.minX + 5, y: c.edge(box.minY + 2 + base) - base), anchor: .topLeading)
    }

    /// Plot-wide x for a frequency (both wells share it).
    func x(_ f: Double, _ axis: FRAxis) -> CGFloat { mag.minX + axis.x(f, mag.width) }
    func f(_ x: CGFloat, _ axis: FRAxis) -> Double { axis.f(min(max(x - mag.minX, 0), mag.width), mag.width) }
}

/// Phase axis bounds: fixed ±180° wrapped, fitted to the data unwrapped.
struct FRPhaseBounds: Equatable {
    var low: Double
    var high: Double
    static let wrapped = FRPhaseBounds(low: -180, high: 180)
}

/// Phase traces, one per curve that carries phase, clipped to the visible band
/// and unwrapped if asked.
///
/// Clipping *before* unwrapping is deliberate: outside the sweep band the
/// deconvolution has nothing to divide by and returns noise, and unwrapping
/// through that noise accumulates a bogus offset that corrupts the in-band
/// slope. Restricting to what's on screen means zooming into the crossover
/// also cleans up the unwrap.
enum FRPhase {
    typealias Trace = (color: Color, points: [(f: Double, deg: Double)])

    static func traces(_ curves: [FRCurve], fLow: Double, fHigh: Double, unwrap: Bool) -> [Trace] {
        curves.compactMap { curve in
            guard !curve.phaseDegrees.isEmpty else { return nil }
            let n = min(curve.frequencies.count, curve.phaseDegrees.count)
            var freqs: [Double] = []
            var raw: [Float] = []
            for i in 0..<n {
                let f = curve.frequencies[i]
                if f > fHigh { break }
                guard f >= fLow else { continue }
                freqs.append(f)
                raw.append(curve.phaseDegrees[i])
            }
            guard freqs.count > 1 else { return nil }
            let degs = unwrap ? PhaseUnwrap.degrees(raw) : raw.map(Double.init)
            return (curve.color, zip(freqs, degs).map { (f: $0.0, deg: $0.1) })
        }
    }

    /// Unwrapped: fitted to the data, rounded out to whole 90° steps so the
    /// gridlines stay meaningful.
    static func bounds(_ curves: [FRCurve], fLow: Double, fHigh: Double, unwrap: Bool) -> FRPhaseBounds {
        guard unwrap else { return .wrapped }
        var low = Double.greatestFiniteMagnitude
        var high = -Double.greatestFiniteMagnitude
        for trace in traces(curves, fLow: fLow, fHigh: fHigh, unwrap: true) {
            for p in trace.points { low = min(low, p.deg); high = max(high, p.deg) }
        }
        guard low < high else { return .wrapped }
        let pad = max((high - low) * 0.08, 15)
        return FRPhaseBounds(low: ((low - pad) / 90).rounded(.down) * 90,
                             high: ((high + pad) / 90).rounded(.up) * 90)
    }

    /// Up to 5 evenly-spaced labelled gridlines across the range in use.
    static func ticks(_ b: FRPhaseBounds, unwrap: Bool) -> [Double] {
        guard unwrap else { return [180, 135, 90, 45, 0, -45, -90, -135, -180] }
        let span = b.high - b.low
        guard span > 0 else { return [0] }
        let step = max((span / 4 / 90).rounded() * 90, 90)
        return stride(from: b.low, through: b.high, by: step).map { $0 }
    }
}

struct FRPlotView: View {
    /// The full audio span the axis defaults to, and the limits any zoom is
    /// clamped into. Shared with `AppModel`'s zoom state so "full range" means
    /// the same thing in both places.
    static let fullLow: Double = 20
    static let fullHigh: Double = 20_000

    /// Ignore a right-drag shorter than this — a stray right-click shouldn't
    /// zoom the axis into a sliver.
    private static let minDragPixels: CGFloat = 6

    @Environment(\.displayScale) private var scale

    /// Curves that don't move while the trial delay is dragged (the overlays).
    let staticCurves: [FRCurve]
    /// The delayed live curve and the predicted sum.
    var movingCurves: [FRCurve] = []
    var showPhase = false
    var unwrapPhase = false
    var fLow: Double = FRPlotView.fullLow
    var fHigh: Double = FRPlotView.fullHigh
    var dbTop: Double = 20
    var dbRange: Double = 80
    /// Right-drag a band to zoom the frequency axis. Omit for a fixed-axis plot.
    var onZoomToRange: ((Double, Double) -> Void)? = nil
    /// Escape → back to full range. Returns true if there was a zoom to undo.
    var onResetZoom: (() -> Bool)? = nil
    /// Scroll over the plot: (deltaY, precise, shift). Omit for a fixed dB scale.
    var onScrollDB: ((CGFloat, Bool, Bool) -> Void)? = nil
    /// Double-click: fit the dB scale to the curves.
    var onFitDB: (() -> Void)? = nil
    /// Phase strip title, naming the common timing reference when there is one.
    var phaseCaption = "PHASE"

    @State private var hoverLocation: CGPoint? = nil
    @State private var dragBand: DragBand? = nil

    /// Everything static, for callers with a single list (previews, other tabs).
    init(curves: [FRCurve], showPhase: Bool = false, unwrapPhase: Bool = false,
         fLow: Double = FRPlotView.fullLow, fHigh: Double = FRPlotView.fullHigh) {
        self.init(staticCurves: curves, movingCurves: [], showPhase: showPhase, unwrapPhase: unwrapPhase,
                  fLow: fLow, fHigh: fHigh)
    }

    init(staticCurves: [FRCurve], movingCurves: [FRCurve], showPhase: Bool, unwrapPhase: Bool,
         fLow: Double, fHigh: Double, dbTop: Double = 20, dbRange: Double = 80,
         onZoomToRange: ((Double, Double) -> Void)? = nil, onResetZoom: (() -> Bool)? = nil,
         onScrollDB: ((CGFloat, Bool, Bool) -> Void)? = nil, onFitDB: (() -> Void)? = nil,
         phaseCaption: String = "PHASE") {
        self.phaseCaption = phaseCaption
        self.dbTop = dbTop
        self.dbRange = dbRange
        self.onScrollDB = onScrollDB
        self.onFitDB = onFitDB
        self.staticCurves = staticCurves
        self.movingCurves = movingCurves
        self.showPhase = showPhase
        self.unwrapPhase = unwrapPhase
        self.fLow = fLow
        self.fHigh = fHigh
        self.onZoomToRange = onZoomToRange
        self.onResetZoom = onResetZoom
    }

    /// Pixel bounds of an in-progress right-drag selection.
    private struct DragBand {
        var start: CGFloat
        var current: CGFloat
    }

    private var axis: FRAxis { FRAxis(fLow: fLow, fHigh: fHigh) }
    private var allCurves: [FRCurve] { staticCurves + movingCurves }

    var body: some View {
        let bounds = showPhase
            ? FRPhase.bounds(allCurves, fLow: fLow, fHigh: fHigh, unwrap: unwrapPhase)
            : FRPhaseBounds.wrapped
        return ZStack {
            FRPlotLayer(curves: staticCurves, drawsGrid: true, showPhase: showPhase, unwrapPhase: unwrapPhase,
                        fLow: fLow, fHigh: fHigh, dbTop: dbTop, dbRange: dbRange, phaseBounds: bounds)
                .equatable()
            FRPlotLayer(curves: movingCurves, drawsGrid: false, showPhase: showPhase, unwrapPhase: unwrapPhase,
                        fLow: fLow, fHigh: fHigh, dbTop: dbTop, dbRange: dbRange, phaseBounds: bounds)
                .equatable()
            Canvas { context, size in
                let c = Crisp(scale: scale)
                let layout = FRLayout(size: size, showPhase: showPhase, crisp: c)
                // Captions and legend sit above every trace.
                FRLayout.caption("MAGNITUDE  dB", in: layout.mag, context, c)
                if let ph = layout.phase { FRLayout.caption(phaseCaption.uppercased(), in: ph, context, c) }
                drawLegend(context: context, layout: layout, c: c)
                if let band = dragBand {
                    drawDragBand(band, context: context, layout: layout, c: c)
                }
                if let hover = hoverLocation {
                    drawCursor(at: hover, context: context, layout: layout, c: c, bounds: bounds)
                }
            }
            .allowsHitTesting(false)
        }
        .background(RTAStyle.chrome)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(RTAStyle.hairline, lineWidth: 1))
        .onContinuousHover { hoverPhase in
            switch hoverPhase {
            case .active(let location): hoverLocation = location
            case .ended: hoverLocation = nil
            }
        }
        .overlay(zoomGestureCatcher)
        .overlay(scrollCatcher)
        .onTapGesture(count: 2) { onFitDB?() }
        .help(onScrollDB == nil ? "" : "Scroll: move the dB scale · Shift-scroll: zoom it · Double-click: fit · Right-drag: zoom frequency")
    }

    @ViewBuilder
    private var scrollCatcher: some View {
        if let onScrollDB {
            ScrollZoomCatcher { dy, _, precise, _, _, shift in onScrollDB(dy, precise, shift) }
        }
    }

    @ViewBuilder
    private var zoomGestureCatcher: some View {
        if let onZoomToRange {
            DragZoomCatcher(
                onDragChanged: { start, current, _ in
                    dragBand = DragBand(start: start, current: current)
                },
                onDragEnded: { start, end, size in
                    dragBand = nil
                    guard size.width > 0, abs(end - start) >= Self.minDragPixels else { return }
                    let layout = FRLayout(size: size, showPhase: showPhase, crisp: Crisp(scale: scale))
                    onZoomToRange(layout.f(min(start, end), axis), layout.f(max(start, end), axis))
                },
                onEscape: { onResetZoom?() ?? false }
            )
        }
    }

    /// Names and colours, top-left of the magnitude well, on a dark chip so
    /// they read over the traces. Phase shares each curve's colour, so it needs
    /// no entries of its own.
    private func drawLegend(context: GraphicsContext, layout: FRLayout, c: Crisp) {
        let entries = allCurves.map { ($0.name, $0.color, $0.isTarget) }
        guard entries.count > 1 else { return }
        let rowH: CGFloat = 15
        var widest: CGFloat = 0
        let texts = entries.map { entry -> GraphicsContext.ResolvedText in
            let t = context.resolve(Text(entry.0).font(RTAStyle.tiny).foregroundColor(RTAStyle.text))
            widest = max(widest, t.measure(in: CGSize(width: 400, height: 40)).width)
            return t
        }
        let box = c.rect(CGRect(x: layout.mag.minX + 8, y: layout.mag.minY + 8,
                                width: widest + 44, height: CGFloat(entries.count) * rowH + 8))
        context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(Color.black.opacity(0.55)))
        for (i, entry) in entries.enumerated() {
            let y = box.minY + 4 + rowH * (CGFloat(i) + 0.5)
            var line = Path()
            line.move(to: CGPoint(x: box.minX + 8, y: c.edge(y)))
            line.addLine(to: CGPoint(x: box.minX + 28, y: c.edge(y)))
            context.stroke(line, with: .color(entry.1),
                           style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: entry.2 ? [5, 3] : []))
            let size = texts[i].measure(in: CGSize(width: 400, height: 40))
            let base = texts[i].firstBaseline(in: size)
            context.draw(texts[i], at: CGPoint(x: box.minX + 34, y: c.edge(y - size.height / 2 + base) - base),
                         anchor: .topLeading)
        }
    }

    /// The band being selected by an in-progress right-drag: a low-alpha fill so
    /// the traces underneath stay readable, hard edges, and a live Hz readout —
    /// you're picking a frequency window, so the numbers matter more than the box.
    private func drawDragBand(_ band: DragBand, context: GraphicsContext, layout: FRLayout, c: Crisp) {
        let x0 = max(min(band.start, band.current), layout.mag.minX)
        let x1 = min(max(band.start, band.current), layout.mag.maxX)
        guard x1 - x0 > 0.5 else { return }
        let top = layout.phase?.minY ?? layout.mag.minY
        context.fill(Path(CGRect(x: x0, y: top, width: x1 - x0, height: layout.mag.maxY - top)),
                     with: .color(.white.opacity(0.10)))
        for x in [x0, x1] {
            c.vLine(context, x: x, from: top, to: layout.mag.maxY, color: PlotStyle.cursor)
        }
        c.text(context,
               Text("\(FRAxis.tickLabel(layout.f(x0, axis)))–\(FRAxis.tickLabel(layout.f(x1, axis))) Hz")
                   .font(RTAStyle.readout).foregroundColor(.white),
               at: CGPoint(x: (x0 + x1) / 2, y: layout.mag.maxY - 18), anchor: .center)
    }

    private func drawCursor(at location: CGPoint, context: GraphicsContext, layout: FRLayout, c: Crisp,
                            bounds: FRPhaseBounds) {
        let mag = layout.mag
        guard location.x >= mag.minX, location.x <= mag.maxX else { return }
        let top = layout.phase?.minY ?? mag.minY
        if let ph = layout.phase {
            c.vLine(context, x: location.x, from: ph.minY, to: ph.maxY, color: PlotStyle.cursor)
        }
        c.vLine(context, x: location.x, from: mag.minY, to: mag.maxY, color: PlotStyle.cursor)

        let f = layout.f(location.x, axis)
        var readout = f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.1f Hz", f)
        if let main = allCurves.last(where: { !$0.isTarget }),
           let idx = Self.nearestIndex(in: main.frequencies, to: f),
           idx < main.magnitudesDB.count {
            let db = Double(main.magnitudesDB[idx])
            readout += String(format: "   %.1f dB", db)
            let y = mag.minY + CGFloat((dbTop - db) / dbRange) * mag.height
            if y >= mag.minY, y <= mag.maxY {
                context.fill(Path(ellipseIn: CGRect(x: location.x - 3.5, y: y - 3.5, width: 7, height: 7)),
                             with: .color(main.color))
                context.stroke(Path(ellipseIn: CGRect(x: location.x - 3.5, y: y - 3.5, width: 7, height: 7)),
                               with: .color(.white), lineWidth: 1)
            }
            // Read phase off the same curve the dB figure came from, so the two
            // numbers under the cursor always describe one measurement.
            if showPhase, let ph = layout.phase, idx < main.phaseDegrees.count {
                let deg = Double(main.phaseDegrees[idx])
                readout += String(format: "   %.0f°", deg)
                if !unwrapPhase {
                    let py = ph.minY + CGFloat((bounds.high - deg) / (bounds.high - bounds.low)) * ph.height
                    context.fill(Path(ellipseIn: CGRect(x: location.x - 3, y: py - 3, width: 6, height: 6)),
                                 with: .color(main.color))
                }
            }
        }
        let label = context.resolve(Text(readout.replacingOccurrences(of: "-", with: "−"))
            .font(RTAStyle.readout).foregroundColor(.white))
        let ts = label.measure(in: CGSize(width: 500, height: 40))
        let right = location.x > mag.maxX - ts.width - 30
        let bx = right ? location.x - ts.width - 18 : location.x + 8
        let bg = c.rect(CGRect(x: bx, y: top + 6, width: ts.width + 12, height: ts.height + 6))
        context.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(Color.black.opacity(0.78)))
        let base = label.firstBaseline(in: ts)
        context.draw(label, at: CGPoint(x: bg.minX + 6, y: c.edge(bg.minY + 3 + base) - base), anchor: .topLeading)
    }

    private static func nearestIndex(in freqs: [Double], to f: Double) -> Int? {
        guard !freqs.isEmpty else { return nil }
        var lo = 0
        var hi = freqs.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if freqs[mid] < f { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// Log-frequency axis maths shared by the plot layer and the cursor overlay.
struct FRAxis {
    let fLow: Double
    let fHigh: Double

    private var logLow: Double { log10(fLow) }
    private var logSpan: Double { log10(fHigh) - log10(fLow) }

    func x(_ f: Double, _ width: CGFloat) -> CGFloat {
        CGFloat((log10(f) - logLow) / logSpan) * width
    }

    func f(_ x: CGFloat, _ width: CGFloat) -> Double {
        pow(10, logLow + Double(x / width) * logSpan)
    }

    /// Axis label for a frequency. Handles the zoomed-in cases the old
    /// `Int(f / 1000)` formatting got wrong — 1200 Hz read as "1k".
    static func tickLabel(_ f: Double) -> String {
        if f >= 1000 {
            let k = f / 1000
            return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return f == f.rounded() ? "\(Int(f))" : String(format: "%.1f", f)
    }
}

/// One layer of the FR plot. Equatable so it only redraws when what it shows
/// changes — curve arrays compare in O(1) when they're the same storage, which
/// they are between redraws now that the derived curves are cached.
struct FRPlotLayer: View, Equatable {
    @Environment(\.displayScale) private var scale
    let curves: [FRCurve]
    /// The bottom layer draws the wells, grid and labels; the moving layer only curves.
    let drawsGrid: Bool
    let showPhase: Bool
    let unwrapPhase: Bool
    let fLow: Double
    let fHigh: Double
    let dbTop: Double
    let dbRange: Double
    let phaseBounds: FRPhaseBounds

    static func == (a: FRPlotLayer, b: FRPlotLayer) -> Bool {
        guard a.drawsGrid == b.drawsGrid, a.showPhase == b.showPhase, a.unwrapPhase == b.unwrapPhase,
              a.fLow == b.fLow, a.fHigh == b.fHigh,
              a.dbTop == b.dbTop, a.dbRange == b.dbRange, a.phaseBounds == b.phaseBounds,
              a.curves.count == b.curves.count else { return false }
        for (x, y) in zip(a.curves, b.curves) {
            guard x.id == y.id, x.name == y.name, x.color == y.color,
                  x.isTarget == y.isTarget, x.isCombined == y.isCombined,
                  x.frequencies == y.frequencies, x.magnitudesDB == y.magnitudesDB,
                  x.phaseDegrees == y.phaseDegrees else { return false }
        }
        return true
    }

    private var axis: FRAxis { FRAxis(fLow: fLow, fHigh: fHigh) }

    var body: some View {
        Canvas { context, size in
            let c = Crisp(scale: scale)
            let layout = FRLayout(size: size, showPhase: showPhase, crisp: c)
            if drawsGrid { drawGrid(context, layout, c) }
            if let ph = layout.phase {
                var inner = context
                inner.clip(to: Path(ph))
                // Built ONCE per draw: phaseTraces used to be recomputed inside every
                // y lookup — O(N²), ~50 s per frame with Unwrap on.
                drawPhase(FRPhase.traces(curves, fLow: fLow, fHigh: fHigh, unwrap: unwrapPhase), inner, ph)
            }
            var inner = context
            inner.clip(to: Path(layout.mag))
            for curve in curves { drawCurve(curve, inner, layout.mag) }
            if drawsGrid {
                c.frame(context, layout.mag, color: RTAStyle.plotFrame)
                if let ph = layout.phase { c.frame(context, ph, color: RTAStyle.plotFrame) }
            }
        }
    }

    private static let decadeTicks: [Double] = [
        20, 30, 40, 50, 60, 80, 100, 200, 300, 400, 500, 600, 800,
        1000, 2000, 3000, 4000, 5000, 6000, 8000, 10_000, 20_000
    ]
    private static let labeledTicks: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10_000, 20_000]

    /// Frequency gridlines for whatever span is visible, and whether each is
    /// labelled. The fixed decade set thins out badly once you zoom into a
    /// crossover — 60–90 Hz leaves a single tick and no label at all — so a
    /// narrow span falls back to evenly-spaced round numbers, all labelled.
    private var frequencyTicks: [(f: Double, labeled: Bool)] {
        let inSpan = Self.decadeTicks.filter { $0 >= fLow && $0 <= fHigh }
        if inSpan.count >= 4 {
            return inSpan.map { ($0, Self.labeledTicks.contains($0)) }
        }
        let target = (fHigh - fLow) / 5
        guard target > 0 else { return inSpan.map { ($0, true) } }
        let magnitude = pow(10, log10(target).rounded(.down))
        let step = [1.0, 2.0, 5.0, 10.0].first { magnitude * $0 >= target }.map { magnitude * $0 }
            ?? magnitude * 10
        var ticks: [(f: Double, labeled: Bool)] = []
        var f = (fLow / step).rounded(.up) * step
        while f <= fHigh {
            ticks.append((f, true))
            f += step
        }
        return ticks.isEmpty ? inSpan.map { ($0, true) } : ticks
    }

    private func yFor(_ db: Double, _ r: CGRect) -> CGFloat {
        r.minY + CGFloat((dbTop - db) / dbRange) * r.height
    }

    private func yForPhase(_ deg: Double, _ r: CGRect) -> CGFloat {
        let span = phaseBounds.high - phaseBounds.low
        guard span > 0 else { return r.midY }
        return r.minY + CGFloat((phaseBounds.high - deg) / span) * r.height
    }

    private func label(_ s: String) -> Text {
        Text(s.replacingOccurrences(of: "-", with: "−")).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
    }

    private func drawGrid(_ context: GraphicsContext, _ layout: FRLayout, _ c: Crisp) {
        let mag = layout.mag
        context.fill(Path(mag), with: .color(RTAStyle.plotBG))
        if let ph = layout.phase { context.fill(Path(ph), with: .color(RTAStyle.plotBG)) }

        let ticks = frequencyTicks
        for tick in ticks {
            let x = layout.x(tick.f, axis)
            let color = tick.f == 1000 ? RTAStyle.gridStrong : (tick.labeled ? RTAStyle.grid : RTAStyle.grid.opacity(0.5))
            c.vLine(context, x: x, from: mag.minY, to: mag.maxY, color: color)
            if let ph = layout.phase { c.vLine(context, x: x, from: ph.minY, to: ph.maxY, color: color) }
            if tick.labeled {
                c.text(context, label(FRAxis.tickLabel(tick.f)), at: CGPoint(x: x, y: mag.maxY + 11), anchor: .center)
            }
        }

        let step: Double = dbRange <= 42 ? 3 : (dbRange <= 84 ? 6 : 12)
        var db = (dbTop / step).rounded(.down) * step
        while db >= dbTop - dbRange - 0.001 {
            let y = yFor(db, mag)
            c.hLine(context, y: y, from: mag.minX, to: mag.maxX, color: db == 0 ? RTAStyle.gridStrong : RTAStyle.grid)
            c.text(context, label("\(Int(db))"), at: CGPoint(x: mag.minX - 7, y: y), anchor: .trailing)
            db -= step
        }

        if let ph = layout.phase {
            for deg in FRPhase.ticks(phaseBounds, unwrap: unwrapPhase) {
                let y = yForPhase(deg, ph)
                guard y.isFinite else { continue }
                c.hLine(context, y: y, from: ph.minX, to: ph.maxX, color: deg == 0 ? RTAStyle.gridStrong : RTAStyle.grid)
                c.text(context, label("\(Int(deg))°"), at: CGPoint(x: ph.minX - 7, y: y), anchor: .trailing)
            }
        }
    }

    /// One solid trace per curve carrying phase, in that curve's own colour, so two
    /// sources' phase can be followed independently through the crossover.
    ///
    /// Thinned to one point per half-pixel column: above ~1 kHz a 64k FFT puts
    /// hundreds of bins in each pixel, and stroking them all is pure cost.
    private func drawPhase(_ traces: [FRPhase.Trace], _ context: GraphicsContext, _ r: CGRect) {
        for trace in traces {
            var path = Path()
            var started = false
            var lastY: CGFloat? = nil
            var lastColumn = Int.min
            for point in trace.points {
                let p = CGPoint(x: r.minX + axis.x(point.f, r.width), y: yForPhase(point.deg, r))
                guard p.y.isFinite else { continue }
                let column = Int(p.x * 2)
                // Wrapped phase jumps the full strip height at ±180 — break the line
                // there rather than stroking a vertical bar across the strip.
                let wraps = !unwrapPhase && started && lastY.map { abs(p.y - $0) > r.height * 0.5 } ?? false
                if column == lastColumn && !wraps { continue }
                lastColumn = column
                if wraps { started = false }
                if started { path.addLine(to: p) } else { path.move(to: p); started = true }
                lastY = p.y
            }
            context.stroke(path, with: .color(trace.color),
                           style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
        }
    }

    /// Magnitude trace, decimated per pixel column to its first / min / max / last
    /// value. Peaks and notches survive exactly (the min/max envelope is kept), but
    /// a 32k-bin curve becomes at most ~4 points per pixel instead of hundreds.
    /// Drawn with a soft drop shadow so each line stands off the grid.
    private func drawCurve(_ curve: FRCurve, _ context: GraphicsContext, _ r: CGRect) {
        var path = Path()
        var started = false
        var column = Int.min
        var colX: CGFloat = 0
        var yFirst: CGFloat = 0, yMin: CGFloat = 0, yMax: CGFloat = 0, yLast: CGFloat = 0

        func add(_ y: CGFloat) {
            let p = CGPoint(x: colX, y: y)
            if started { path.addLine(to: p) } else { path.move(to: p); started = true }
        }
        func flush() {
            guard column != Int.min else { return }
            add(yFirst)
            if yMin != yFirst { add(yMin) }
            if yMax != yMin { add(yMax) }
            if yLast != yMax { add(yLast) }
        }

        let n = min(curve.frequencies.count, curve.magnitudesDB.count)
        for i in 0..<n {
            let f = curve.frequencies[i]
            if f > fHigh { break }
            guard f >= fLow else { continue }
            let x = r.minX + axis.x(f, r.width)
            let y = yFor(Double(curve.magnitudesDB[i]), r)
            guard y.isFinite else { continue }
            let col = Int(x)
            if col != column {
                flush()
                column = col
                colX = x
                yFirst = y; yMin = y; yMax = y; yLast = y
            } else {
                yMin = max(yMin, y)   // screen y grows downward: "min dB" = larger y
                yMax = min(yMax, y)
                yLast = y
            }
        }
        flush()

        let style = StrokeStyle(lineWidth: curve.isTarget ? 1.5 : 2.1, lineCap: .round, lineJoin: .round,
                                dash: curve.isTarget ? [6, 4] : [])
        if curve.isTarget {
            context.stroke(path, with: .color(curve.color), style: style)
        } else {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.6), radius: 3, x: 0, y: 2))
                layer.stroke(path, with: .color(curve.color), style: style)
            }
        }
    }
}

// MARK: - Impulse response plot (time domain with cursor / marker / gate)

struct IRPlotView: View {
    let samples: [Float]
    let sampleRate: Double
    /// Visible sample window (zoom/pan). Caller clamps these to valid bounds.
    let visibleStart: Int
    let visibleLength: Int
    var ampZoom: Double = 1
    var signalPeak: Float = 1
    // Frozen reference IR for delay comparison.
    var frozenSamples: [Float] = []
    var frozenPeak: Float = 1
    var frozenPeakIndex: Int = 0
    var currentPeakIndex: Int = 0
    var deltaMs: Double? = nil
    @Binding var cursorSample: Int
    @Binding var markerSample: Int?
    var onGateChanged: () -> Void
    var onZoom: (Double, Int) -> Void
    var onAmpZoom: (Double) -> Void = { _ in }
    var onPan: (Int) -> Void = { _ in }

    var body: some View {
        GeometryReader { geo in
            PlotStyle.panel(
                Canvas { context, size in
                    drawWaveform(context: context, size: size)
                    drawGate(context: context, size: size)
                    drawDelta(context: context, size: size)
                }
                .overlay(
                    ScrollZoomCatcher { dy, dx, precise, loc, size, shift in
                        // Trackpad step was 0.006 (~3% per tick): zooming 190k samples down
                        // to a few ms took hundreds of ticks of swiping. 0.015 ≈ 2.5× faster.
                        let unit: Double = precise ? 0.015 : 0.15
                        if shift {
                            // Vertical (amplitude) magnification.
                            onAmpZoom(exp(Double(dy) * unit))
                        } else {
                            // Scroll up = zoom in, centred on the pointer.
                            let pivot = sampleFor(x: loc.x, width: size.width)
                            onZoom(exp(Double(-dy) * unit), pivot)
                            if abs(dx) > 0 {
                                onPan(Int(Double(dx) / size.width * Double(visibleLength)))
                            }
                        }
                    }
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { value in
                            let idx = sampleFor(x: value.location.x, width: geo.size.width)
                            if NSEvent.modifierFlags.contains(.shift) {
                                markerSample = idx
                            } else {
                                cursorSample = idx
                            }
                            onGateChanged()
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onEnded { scale in
                            // Pinch out (scale > 1) narrows the window = zoom in.
                            let pivot = visibleStart + visibleLength / 2
                            onZoom(1.0 / Double(scale), pivot)
                        }
                )
            )
        }
    }

    private func xFor(_ sample: Int, _ width: CGFloat) -> CGFloat {
        CGFloat(sample - visibleStart) / CGFloat(max(visibleLength, 1)) * width
    }

    private func clampY(_ y: CGFloat, _ height: CGFloat) -> CGFloat {
        min(max(y, 0), height)
    }

    private func sampleFor(x: CGFloat, width: CGFloat) -> Int {
        guard width > 0, !samples.isEmpty else { return 0 }
        let s = visibleStart + Int(x / width * CGFloat(visibleLength))
        return min(max(s, 0), samples.count - 1)
    }

    private func drawWaveform(context: GraphicsContext, size: CGSize) {
        guard !samples.isEmpty else {
            context.draw(Text("No impulse response — run a measurement or load a .pir file.")
                .font(.callout).foregroundColor(PlotStyle.label),
                at: CGPoint(x: size.width / 2, y: size.height / 2))
            return
        }
        // Horizontal zero line.
        let mid = size.height / 2
        var zero = Path()
        zero.move(to: CGPoint(x: 0, y: mid))
        zero.addLine(to: CGPoint(x: size.width, y: mid))
        context.stroke(zero, with: .color(PlotStyle.gridMinor), lineWidth: 1)

        // Frozen reference trace (behind), then the current trace on top.
        if !frozenSamples.isEmpty {
            drawTrace(context: context, size: size, samples: frozenSamples,
                      peak: frozenPeak, color: PlotStyle.phase.opacity(0.55), lineWidth: 1)
        }
        drawTrace(context: context, size: size, samples: samples,
                  peak: signalPeak, color: PlotStyle.trace, lineWidth: 1)

        if ampZoom > 1.01 {
            context.draw(
                Text(String(format: "×%.0f", ampZoom)).font(PlotStyle.labelFont)
                    .foregroundColor(PlotStyle.label),
                at: CGPoint(x: size.width - 6, y: 10), anchor: .trailing)
        }

        // Time axis labels reflect the visible window.
        let winStart = min(max(visibleStart, 0), samples.count - 1)
        let winLen = max(min(visibleStart + visibleLength, samples.count) - winStart, 1)
        for fraction in stride(from: 0.0, through: 1.0, by: 0.25) {
            let sample = Double(winStart) + Double(winLen) * fraction
            let ms = sample / sampleRate * 1000
            let anchor: UnitPoint = fraction == 0 ? .leading : fraction == 1 ? .trailing : .center
            let x = CGFloat(fraction) * size.width + (fraction == 0 ? 4 : fraction == 1 ? -4 : 0)
            context.draw(
                Text(String(format: "%.2f ms", ms)).font(PlotStyle.labelFont)
                    .foregroundColor(PlotStyle.label),
                at: CGPoint(x: x, y: size.height - 9), anchor: anchor)
        }
    }

    /// Draws one min/max waveform trace across the visible window.
    private func drawTrace(context: GraphicsContext, size: CGSize,
                           samples: [Float], peak: Float, color: Color, lineWidth: CGFloat) {
        guard !samples.isEmpty else { return }
        let mid = size.height / 2
        let pk = max(peak, 1e-9)
        let gain = CGFloat(ampZoom)
        let columns = max(Int(size.width), 1)
        let winStart = min(max(visibleStart, 0), samples.count - 1)
        let winEnd = min(winStart + visibleLength, samples.count)
        let winLen = max(winEnd - winStart, 1)
        let samplesPerColumn = Double(winLen) / Double(columns)

        var path = Path()
        for col in 0..<columns {
            let s0 = winStart + Int(Double(col) * samplesPerColumn)
            let s1 = winStart + Int(Double(col + 1) * samplesPerColumn)
            guard s0 < samples.count else { break }
            let end = min(max(s1, s0 + 1), samples.count)
            var lo = samples[s0]
            var hi = samples[s0]
            for i in s0..<end {
                lo = min(lo, samples[i])
                hi = max(hi, samples[i])
            }
            let x = CGFloat(col)
            let yHi = clampY(mid - CGFloat(hi / pk) * mid * 0.9 * gain, size.height)
            let yLo = clampY(mid - CGFloat(lo / pk) * mid * 0.9 * gain, size.height)
            path.move(to: CGPoint(x: x, y: yHi))
            path.addLine(to: CGPoint(x: x, y: max(yLo, yHi + 0.5)))
        }
        context.stroke(path, with: .color(color), lineWidth: lineWidth)
    }

    /// Marks the frozen reference arrival and calls out the delay difference.
    private func drawDelta(context: GraphicsContext, size: CGSize) {
        guard !frozenSamples.isEmpty, let delta = deltaMs else { return }
        let refX = xFor(frozenPeakIndex, size.width)
        if refX >= 0, refX <= size.width {
            var line = Path()
            line.move(to: CGPoint(x: refX, y: 0))
            line.addLine(to: CGPoint(x: refX, y: size.height))
            context.stroke(line, with: .color(PlotStyle.phase),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            context.draw(
                Text("ref").font(PlotStyle.labelFont).foregroundColor(PlotStyle.phase),
                at: CGPoint(x: refX + 3, y: 22), anchor: .leading)
        }
        let curX = xFor(currentPeakIndex, size.width)
        let distance = Acoustics.distanceMeters(forDeltaMs: abs(delta))
        let text = String(format: "Δ %.2f ms   %.2f m", delta, distance)
        let cx = min(max((refX + curX) / 2, 70), size.width - 70)
        context.draw(
            Text(text).font(PlotStyle.readoutFont).foregroundColor(.white),
            at: CGPoint(x: cx, y: 38), anchor: .center)
    }

    private func drawGate(context: GraphicsContext, size: CGSize) {
        guard !samples.isEmpty else { return }
        let cursorX = xFor(cursorSample, size.width)
        if cursorX >= 0, cursorX <= size.width {
            var cursorPath = Path()
            cursorPath.move(to: CGPoint(x: cursorX, y: 0))
            cursorPath.addLine(to: CGPoint(x: cursorX, y: size.height))
            context.stroke(cursorPath, with: .color(PlotStyle.trace.opacity(0.9)), lineWidth: 1)
        }

        if let marker = markerSample {
            let markerX = xFor(marker, size.width)
            if markerX >= 0, markerX <= size.width {
                var markerPath = Path()
                markerPath.move(to: CGPoint(x: markerX, y: 0))
                markerPath.addLine(to: CGPoint(x: markerX, y: size.height))
                context.stroke(markerPath, with: .color(PlotStyle.target), lineWidth: 1)
            }

            // Fill the gate region (clipped to the visible plot).
            let gateLo = max(min(cursorX, markerX), 0)
            let gateHi = min(max(cursorX, markerX), size.width)
            if gateHi > gateLo {
                let gateRect = CGRect(x: gateLo, y: 0, width: gateHi - gateLo, height: size.height)
                context.fill(Path(gateRect), with: .color(PlotStyle.gateFill))
            }
            let gateMs = Double(marker - cursorSample) / sampleRate * 1000
            context.draw(
                Text(String(format: "gate %.2f ms", gateMs))
                    .font(PlotStyle.readoutFont).foregroundColor(PlotStyle.trace),
                at: CGPoint(x: min(max((gateLo + gateHi) / 2, 40), size.width - 40), y: 12))
        }
    }
}
