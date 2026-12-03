import SwiftUI
import ArtaDSP

// MARK: - Style
//
// Styled after the analyser people know from FOH (Smaart): a charcoal plot well
// with a visible grid, a soft mint live trace with a crisp edge, pastel
// see-through reference traces, quiet grey type, dark control chrome around it.
// Every line is drawn on whole device pixels (see `Crisp`) so it stays sharp on
// a 1x external monitor as well as Retina.

enum RTAStyle {
    static let plotBG = Color(red: 0.042, green: 0.045, blue: 0.052)
    static let chrome = Color(white: 0.075)
    static let chromeRaised = Color(white: 0.12)
    static let hairline = Color.white.opacity(0.10)
    static let grid = Color.white.opacity(0.085)
    static let gridStrong = Color.white.opacity(0.17)
    static let plotFrame = Color.white.opacity(0.16)
    static let text = Color(white: 0.86)
    static let dim = Color(white: 0.52)
    /// Live spectrum: soft mint fill, deeper mint edge.
    static let mint = Color(red: 0.58, green: 0.91, blue: 0.73)
    static let mintEdge = Color(red: 0.30, green: 0.72, blue: 0.50)
    /// Meters and "good" states.
    static let green = Color(red: 0.27, green: 0.80, blue: 0.47)
    static let greenText = Color(red: 0.45, green: 0.90, blue: 0.62)
    static let accent = Color(red: 1.00, green: 0.64, blue: 0.24)
    static let target = Color(red: 0.96, green: 0.30, blue: 0.27)
    static let peakHold = Color.white.opacity(0.70)
    static let crosshair = Color.white.opacity(0.30)

    static let tiny = Font.system(size: 10, weight: .medium).monospacedDigit()
    static let small = Font.system(size: 11, weight: .medium)
    static let readout = Font.system(size: 11, weight: .semibold).monospacedDigit()

    static func bandingLabel(_ b: Int) -> String { "1/\(b) Oct" }
    static func hz(_ f: Double) -> String {
        f >= 1000 ? String(format: f >= 10_000 ? "%.1f kHz" : "%.2f kHz", f / 1000)
                  : String(format: f >= 100 ? "%.0f Hz" : "%.1f Hz", f)
    }
}

/// True only for `--render-rta` design previews: ImageRenderer can't draw
/// AppKit-backed controls (menus, switches, scroll views, NSView catchers), so
/// those swap for plain drawn stand-ins. Never set in the running app.
private struct OffscreenRenderKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var rtaOffscreen: Bool {
        get { self[OffscreenRenderKey.self] }
        set { self[OffscreenRenderKey.self] = newValue }
    }
}

// MARK: - Panel

/// Live spectrum of the input, running whenever this tab is showing.
struct RTAPanel: View {
    @EnvironmentObject var model: AppModel
    @State private var showTraces = false
    @State private var showSettings = false
    @State private var showTarget = true
    @State private var dbTop: Double = 0
    @State private var dbRange: Double = 96

    private var target: FRCurve? { model.overlays.last(where: \.isTarget) }

    var body: some View {
        RTAPanelBody(rta: model.rta, averaging: $model.rtaAveraging, fftSize: $model.rtaFFTSize,
                     target: target, showTraces: $showTraces, showSettings: $showSettings,
                     showTarget: $showTarget, dbTop: $dbTop, dbRange: $dbRange,
                     onRestart: { model.restartRTAIfRunning() },
                     onLoadTarget: { model.loadTargetCurve() })
            .padding(8)
            // The input device only supports one tap at a time, so the RTA runs
            // exactly while its tab is visible and hands the input back on the way out.
            .onAppear { model.startRTA() }
            .onDisappear { model.stopRTA() }
    }
}

/// The panel's layout, free of AppModel so it can also be rendered offscreen
/// (`--render-rta`) for design review.
struct RTAPanelBody: View {
    @ObservedObject var rta: RTA
    @Binding var averaging: RTASpectrum.Averaging
    @Binding var fftSize: Int
    let target: FRCurve?
    @Binding var showTraces: Bool
    @Binding var showSettings: Bool
    @Binding var showTarget: Bool
    @Binding var dbTop: Double
    @Binding var dbRange: Double
    let onRestart: () -> Void
    let onLoadTarget: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            RTALevelColumn(rta: rta, averaging: averaging)
                .frame(width: 132)
            Rectangle().fill(RTAStyle.hairline).frame(width: 1)
            VStack(spacing: 0) {
                RTATopBar(rta: rta, averaging: $averaging, fftSize: fftSize,
                          onAveragingChange: onRestart)
                Rectangle().fill(RTAStyle.hairline).frame(height: 1)
                RTAPlot(rta: rta, target: showTarget ? target : nil,
                        dbTop: $dbTop, dbRange: $dbRange)
            }
            if showTraces {
                Rectangle().fill(RTAStyle.hairline).frame(width: 1)
                RTATracesPanel(rta: rta)
                    .frame(width: 256)
                    .transition(.move(edge: .trailing))
            }
            Rectangle().fill(RTAStyle.hairline).frame(width: 1)
            RTAIconRail(rta: rta, showTraces: $showTraces, showSettings: $showSettings) {
                RTASettings(fftSize: $fftSize, rta: rta,
                            hasTarget: target != nil, showTarget: $showTarget,
                            onFFTChange: onRestart, onLoadTarget: onLoadTarget)
            }
            .frame(width: 64)
        }
        .background(RTAStyle.chrome)
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(RTAStyle.hairline, lineWidth: 1))
        .animation(.easeOut(duration: 0.18), value: showTraces)
    }
}

// MARK: - Top bar

private struct RTATopBar: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var rta: RTA
    @Binding var averaging: RTASpectrum.Averaging
    let fftSize: Int
    let onAveragingChange: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if offscreen {
                pillText("Averaging", averagingName).modifier(Pill())
                pillText("Banding", RTAStyle.bandingLabel(rta.banding)).modifier(Pill())
            } else {
            Menu {
                Picker("Averaging", selection: $averaging) {
                    Text("Off").tag(RTASpectrum.Averaging.off)
                    Text("Fast  (125 ms)").tag(RTASpectrum.Averaging.fast)
                    Text("Slow  (1 s)").tag(RTASpectrum.Averaging.slow)
                }
                .pickerStyle(.inline)
            } label: {
                pillText("Averaging", averagingName)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .modifier(Pill())
            .onChange(of: averaging) { _ in onAveragingChange() }

            Menu {
                Picker("Banding", selection: $rta.banding) {
                    ForEach(RTA.bandingChoices, id: \.self) { b in
                        Text(RTAStyle.bandingLabel(b)).tag(b)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                pillText("Banding", RTAStyle.bandingLabel(rta.banding))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .modifier(Pill())
            }

            HStack(spacing: 6) {
                Text("Peak").foregroundColor(RTAStyle.dim)
                Text(peakText)
                    .font(RTAStyle.readout)
                    .foregroundColor(RTAStyle.text)
                    .frame(minWidth: 64, alignment: .leading)
            }
            .font(RTAStyle.small)
            .modifier(Pill())

            Spacer(minLength: 8)

            if let error = rta.error {
                Text(error).font(.caption).foregroundColor(.orange).lineLimit(1)
            } else {
                Text(String(format: "FFT %d · %.1f Hz/bin", fftSize, rta.binHz))
                    .font(RTAStyle.tiny)
                    .foregroundColor(RTAStyle.dim)
                statusDot
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(RTAStyle.chrome)
    }

    private var averagingName: String {
        switch averaging {
        case .off: return "Off"
        case .fast: return "Fast"
        case .slow: return "Slow"
        case .custom(let s): return String(format: "%.1f s", s)
        }
    }

    private var peakText: String {
        guard let i = rta.peakIndex, i < rta.bands.count else { return "—" }
        return RTAStyle.hz(rta.bands.centers[i])
    }

    private func pillText(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text("\(title): \(value)")
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
        }
        .font(RTAStyle.small)
    }

    private var statusDot: some View {
        let live = rta.running && !rta.paused
        return HStack(spacing: 5) {
            Circle().fill(live ? RTAStyle.greenText : (rta.paused ? RTAStyle.accent : RTAStyle.dim))
                .frame(width: 7, height: 7)
            Text(rta.paused ? "PAUSED" : (rta.running ? "LIVE" : "OFF"))
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(RTAStyle.dim)
        }
    }
}

private struct Pill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(RTAStyle.chromeRaised))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(RTAStyle.hairline, lineWidth: 1))
    }
}

// MARK: - Level column

private struct RTALevelColumn: View {
    @ObservedObject var rta: RTA
    let averaging: RTASpectrum.Averaging

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("LEVEL")
                .font(.system(size: 9, weight: .bold))
                .tracking(1.2)
                .foregroundColor(RTAStyle.dim)
                .padding(.top, 12)
            Text(levelText(rta.overallDB))
                .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(rta.overallDB > -3 ? .red : RTAStyle.greenText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("dBFS · \(averagingName)")
                .font(RTAStyle.small)
                .foregroundColor(RTAStyle.dim)
                .help("Level relative to digital full scale. smARTA has no mic calibration yet, so this isn't dB SPL.")
            Button {
                rta.resetMax()
            } label: {
                HStack(spacing: 6) {
                    Text("Max").foregroundColor(RTAStyle.dim)
                    Text(levelText(rta.maxDB)).font(RTAStyle.readout).foregroundColor(RTAStyle.text)
                }
                .font(RTAStyle.small)
            }
            .buttonStyle(.plain)
            .help("Click to reset Max")
            .padding(.top, 6)

            RTAMeter(level: rta.overallDB, max: rta.maxDB, live: rta.running && !rta.paused)
                .padding(.top, 14)
                .padding(.bottom, 12)
        }
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RTAStyle.chrome)
    }

    private var averagingName: String {
        switch averaging {
        case .off: return "Off"
        case .fast: return "Fast"
        case .slow: return "Slow"
        case .custom: return "Custom"
        }
    }

    private func levelText(_ db: Float) -> String {
        db <= -150 ? "—" : String(format: "%.1f", db).replacingOccurrences(of: "-", with: "−")
    }
}

/// Vertical bar meter, −60…0 dBFS: green, amber from −12, red from −3, with a
/// max tick. Glides at the display's frame rate while the RTA is live.
private struct RTAMeter: View {
    @Environment(\.displayScale) private var scale
    let level: Float
    let max: Float
    let live: Bool
    @State private var glide = Glide(rise: 0.015, fall: 0.12)
    private let floor: Float = -60

    var body: some View {
        Group {
            if live {
                TimelineView(.animation) { tl in
                    Canvas { context, size in
                        draw(context, size, glide.step(toward: [level], at: tl.date)[0])
                    }
                }
            } else {
                Canvas { context, size in draw(context, size, level) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ level: Float) {
        let c = Crisp(scale: scale)
        let barX: CGFloat = 30
        let barW: CGFloat = 14
        let h = size.height
        func y(_ db: Float) -> CGFloat {
            CGFloat((min(Swift.max(db, floor), 0) / floor)) * h
        }
        // Scale
        var db: Float = 0
        while db >= floor {
            let yy = y(db)
            c.text(context, Text(String(format: "%.0f", db).replacingOccurrences(of: "-", with: "−"))
                        .font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: barX - 7, y: yy), anchor: .trailing)
            c.hLine(context, y: yy, from: barX - 4, to: barX, color: RTAStyle.gridStrong)
            db -= 6
        }
        // Track
        let track = c.rect(CGRect(x: barX, y: 0, width: barW, height: h))
        context.fill(Path(track), with: .color(Color.white.opacity(0.06)))
        // Fill: three solid zones with hard, pixel-aligned joins.
        if level > floor {
            let zones: [(Float, Float, Color)] = [(floor, -12, RTAStyle.green), (-12, -3, RTAStyle.accent),
                                                  (-3, 0, RTAStyle.target)]
            for (lo, hi, color) in zones where level > lo {
                let top = c.edge(y(Swift.min(level, hi))), bottom = c.edge(y(lo))
                context.fill(Path(CGRect(x: track.minX, y: top, width: track.width, height: bottom - top)),
                             with: .color(color))
            }
        }
        // Max tick
        if max > floor {
            c.hLine(context, y: y(max), from: track.minX, to: track.maxX,
                    color: .white.opacity(0.9), pixels: 2 * c.scale)
        }
    }
}

// MARK: - Plot

private struct RTAPlot: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @Environment(\.displayScale) private var scale
    @ObservedObject var rta: RTA
    let target: FRCurve?
    @Binding var dbTop: Double
    @Binding var dbRange: Double
    @State private var hover: CGPoint?
    /// Fit the dB scale to the signal once, when the first spectrum arrives.
    @State private var fitted = false

    var body: some View {
        let geometry = RTAGeometry(dbTop: dbTop, dbRange: dbRange)
        ZStack {
            RTAPlotLayer(
                bands: rta.bands, levels: rta.levelsDB, peakHold: rta.peakHoldDB,
                traces: rta.traces.filter(\.shown), target: target,
                peakIndex: rta.peakIndex, geometry: geometry,
                live: !offscreen && rta.running && !rta.paused)
            Canvas { context, size in
                guard let hover else { return }
                drawHover(at: hover, geometry: geometry, context: context, size: size)
            }
            .allowsHitTesting(false)
        }
        .background(RTAStyle.chrome)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): hover = p
            case .ended: hover = nil
            }
        }
        .onTapGesture(count: 2) { autoFit() }
        .onChange(of: rta.peakIndex) { _ in
            if !fitted, rta.peakIndex != nil { autoFit(); fitted = true }
        }
        .overlay(offscreen ? nil :
            ScrollZoomCatcher { dy, _, precise, _, _, shift in
                if shift {
                    // Shift-scroll: dB range (zoom)
                    let unit = precise ? 0.01 : 0.08
                    dbRange = min(max(dbRange * exp(-Double(dy) * unit), 24), 150)
                } else {
                    // Scroll: slide the dB window up/down
                    dbTop = min(max(dbTop + Double(dy) * (precise ? 0.25 : 3), -120), 40)
                }
            }
        )
        .help("Scroll: move the dB scale · Shift-scroll: zoom it · Double-click: fit")
    }

    private func autoFit() {
        let loudest = Swift.max(rta.levelsDB.max() ?? 0, rta.peakHoldDB.max() ?? -200)
        guard loudest > -150 else { dbTop = 0; dbRange = 96; return }
        dbTop = (Double(loudest) / 6 + 1).rounded(.up) * 6
        dbRange = 72
    }

    private func drawHover(at p: CGPoint, geometry g: RTAGeometry, context: GraphicsContext, size: CGSize) {
        let plot = g.plotRect(size)
        guard plot.contains(p), !rta.bands.centers.isEmpty else { return }
        let f = g.f(p.x, plot)
        // Nearest band by log distance.
        var best = 0
        var bestD = Double.greatestFiniteMagnitude
        for (i, c) in rta.bands.centers.enumerated() {
            let d = abs(log2(c / f))
            if d < bestD { bestD = d; best = i }
        }
        let x = g.x(rta.bands.centers[best], plot)
        Crisp(scale: scale).vLine(context, x: x, from: plot.minY, to: plot.maxY, color: Color.white.opacity(0.5))

        var text = RTAStyle.hz(rta.bands.centers[best])
        if best < rta.levelsDB.count, rta.levelsDB[best] > -150 {
            text += String(format: "   %.1f dBFS", rta.levelsDB[best])
            let y = g.y(Double(rta.levelsDB[best]), plot)
            context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(.white))
        }
        let right = x > plot.maxX - 170
        let label = Text(text).font(RTAStyle.readout).foregroundColor(.white)
        let at = CGPoint(x: right ? x - 8 : x + 8, y: plot.minY + 12)
        let resolved = context.resolve(label)
        let ts = resolved.measure(in: CGSize(width: 400, height: 40))
        let bg = CGRect(x: right ? at.x - ts.width - 6 : at.x - 6, y: at.y - ts.height / 2 - 3,
                        width: ts.width + 12, height: ts.height + 6)
        context.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(Color.black.opacity(0.75)))
        context.draw(resolved, at: at, anchor: right ? .trailing : .leading)
    }
}

/// Axis mapping for the RTA: fixed 20 Hz–20 kHz log axis, adjustable dB window,
/// and margins for the axis labels.
struct RTAGeometry: Equatable {
    var dbTop: Double
    var dbRange: Double
    static let fLow = 20.0, fHigh = 20_000.0
    static let left: CGFloat = 36, bottom: CGFloat = 20, top: CGFloat = 8, right: CGFloat = 10

    func plotRect(_ size: CGSize) -> CGRect {
        CGRect(x: Self.left, y: Self.top,
               width: max(size.width - Self.left - Self.right, 1),
               height: max(size.height - Self.top - Self.bottom, 1))
    }
    func x(_ f: Double, _ r: CGRect) -> CGFloat {
        r.minX + CGFloat(log10(f / Self.fLow) / log10(Self.fHigh / Self.fLow)) * r.width
    }
    func f(_ x: CGFloat, _ r: CGRect) -> Double {
        Self.fLow * pow(Self.fHigh / Self.fLow, Double((x - r.minX) / r.width))
    }
    func y(_ db: Double, _ r: CGRect) -> CGFloat {
        r.minY + CGFloat((dbTop - db) / dbRange) * r.height
    }
}

/// Grid, filled spectra, peak hold, target and peak crosshair. While live it
/// redraws every display frame, easing toward the latest spectrum (`Glide`).
private struct RTAPlotLayer: View {
    @Environment(\.displayScale) private var scale
    let bands: OctaveBandSet
    let levels: [Float]
    let peakHold: [Float]
    let traces: [RTATrace]
    let target: FRCurve?
    let peakIndex: Int?
    let geometry: RTAGeometry
    let live: Bool
    @State private var levelGlide = Glide(rise: 0.02, fall: 0.06)
    @State private var peakGlide = Glide(rise: 0.03, fall: 0.03)

    private static let freqLabels: [(Double, String)] = [
        (31.5, "31.5"), (63, "63"), (125, "125"), (250, "250"), (500, "500"),
        (1000, "1k"), (2000, "2k"), (4000, "4k"), (8000, "8k"), (16000, "16k"),
    ]

    var body: some View {
        if live {
            TimelineView(.animation) { tl in
                Canvas { context, size in
                    draw(context, size,
                         levels: levelGlide.step(toward: levels, at: tl.date),
                         peakHold: peakGlide.step(toward: peakHold, at: tl.date))
                }
            }
        } else {
            Canvas { context, size in draw(context, size, levels: levels, peakHold: peakHold) }
        }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, levels: [Float], peakHold: [Float]) {
        let g = geometry
        let c = Crisp(scale: scale)
        let plot = c.rect(g.plotRect(size))
        context.fill(Path(plot), with: .color(RTAStyle.plotBG))
        drawGrid(context, plot, c)

        var inner = context
        inner.clip(to: Path(plot))
        let shownTraces = traces.filter { $0.levelsDB.count == bands.count }
        // Reference traces underneath, see-through, so the live trace reads on top.
        for t in shownTraces {
            inner.fill(fillPath(t.levelsDB, plot, c), with: .color(t.color.opacity(0.78)))
        }
        if levels.count == bands.count {
            inner.fill(fillPath(levels, plot, c), with: .linearGradient(
                Gradient(colors: [RTAStyle.mint, RTAStyle.mint.opacity(0.80)]),
                startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
        }
        // Outlines on top: a reference stays visible even where it sits under the live fill.
        for t in shownTraces {
            inner.stroke(edgePath(t.levelsDB, plot, c), with: .color(t.color),
                         style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
        if levels.count == bands.count {
            // Soft drop shadow under the live line, so the trace reads as a raised edge.
            let edge = edgePath(levels, plot, c)
            inner.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.6), radius: 3.5, x: 0, y: 2.5))
                layer.stroke(edge, with: .color(RTAStyle.mintEdge),
                             style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }
        }
        if peakHold.count == bands.count {
            inner.stroke(edgePath(peakHold, plot, c), with: .color(RTAStyle.peakHold),
                         style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        }
        if let target { drawTarget(target, inner, plot) }
        if let i = peakIndex, i < levels.count {
            let x = g.x(bands.centers[i], plot)
            let y = g.y(Double(levels[i]), plot)
            c.vLine(inner, x: x, from: plot.minY, to: plot.maxY, color: RTAStyle.crosshair)
            c.hLine(inner, y: y, from: plot.minX, to: plot.maxX, color: RTAStyle.crosshair)
        }
        c.frame(context, plot, color: RTAStyle.plotFrame)
    }

    private func drawGrid(_ context: GraphicsContext, _ plot: CGRect, _ c: Crisp) {
        let g = geometry
        let step: Double = g.dbRange > 100 ? 12 : (g.dbRange > 40 ? 6 : 3)
        var db = (g.dbTop / step).rounded(.down) * step
        while db >= g.dbTop - g.dbRange - 0.001 {
            let y = g.y(db, plot)
            c.hLine(context, y: y, from: plot.minX, to: plot.maxX, color: RTAStyle.grid)
            c.text(context, Text(String(format: "%.0f", db).replacingOccurrences(of: "-", with: "−"))
                        .font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)
            db -= step
        }
        for (f, label) in Self.freqLabels {
            let x = g.x(f, plot)
            c.vLine(context, x: x, from: plot.minY, to: plot.maxY,
                    color: f == 1000 ? RTAStyle.gridStrong : RTAStyle.grid)
            c.text(context, Text(label).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: x, y: plot.maxY + 10), anchor: .center)
        }
    }

    /// Coarse banding (≤ 1/3) draws separate flat-topped bars with a gap, 1/6 a
    /// stepped outline, finer banding a smooth curve through the band centres.
    /// Bars and steps land on whole pixels; all are closed to the floor and filled.
    private func fillPath(_ db: [Float], _ plot: CGRect, _ c: Crisp) -> Path {
        let g = geometry
        var path = Path()
        let floorY = plot.maxY + 2
        if bands.fraction <= 3 {
            let gap: CGFloat = bands.fraction == 1 ? 3 : 2
            for i in 0..<bands.count where db[i] > -150 {
                let x0 = c.edge(g.x(bands.lower[i], plot) + gap / 2)
                let x1 = c.edge(g.x(bands.upper[i], plot) - gap / 2)
                let y = c.edge(min(g.y(Double(db[i]), plot), floorY))
                path.addRect(CGRect(x: x0, y: y, width: max(x1 - x0, c.pixel), height: floorY - y))
            }
            return path
        }
        let pts = profile(db, plot, c)
        guard let first = pts.first, let last = pts.last else { return path }
        path.move(to: CGPoint(x: first.x, y: floorY))
        addProfile(pts, to: &path, startNewSubpath: false)
        path.addLine(to: CGPoint(x: last.x, y: floorY))
        path.closeSubpath()
        return path
    }

    private func edgePath(_ db: [Float], _ plot: CGRect, _ c: Crisp) -> Path {
        var path = Path()
        addProfile(profile(db, plot, c), to: &path, startNewSubpath: true)
        return path
    }

    private var smooth: Bool { bands.fraction > 6 }

    private func addProfile(_ pts: [CGPoint], to path: inout Path, startNewSubpath: Bool) {
        if smooth {
            MonotoneCurve.add(pts, to: &path, startNewSubpath: startNewSubpath)
        } else if let first = pts.first {
            if startNewSubpath { path.move(to: first) } else { path.addLine(to: first) }
            for p in pts.dropFirst() { path.addLine(to: p) }
        }
    }

    /// The top outline: stepped (on whole pixels) for coarse banding,
    /// centre-to-centre for fine.
    private func profile(_ db: [Float], _ plot: CGRect, _ c: Crisp) -> [CGPoint] {
        let g = geometry
        var pts: [CGPoint] = []
        let floorDB = geometry.dbTop - geometry.dbRange - 6
        if !smooth {
            for i in 0..<bands.count {
                let y = c.edge(g.y(Double(max(db[i], Float(floorDB))), plot))
                pts.append(CGPoint(x: c.edge(g.x(bands.lower[i], plot)), y: y))
                pts.append(CGPoint(x: c.edge(g.x(bands.upper[i], plot)), y: y))
            }
        } else {
            for i in 0..<bands.count {
                pts.append(CGPoint(x: g.x(bands.centers[i], plot),
                                   y: g.y(Double(max(db[i], Float(floorDB))), plot)))
            }
            if let f = pts.first { pts.insert(CGPoint(x: g.x(bands.lower[0], plot), y: f.y), at: 0) }
            if let l = pts.last { pts.append(CGPoint(x: g.x(bands.upper[bands.count - 1], plot), y: l.y)) }
        }
        return pts
    }

    /// Target drawn at the band centres, slid up/down so its average over
    /// 250 Hz–4 kHz matches the live spectrum's — a target file's absolute level
    /// is arbitrary, its *shape* is what you're matching.
    private func drawTarget(_ t: FRCurve, _ context: GraphicsContext, _ plot: CGRect) {
        let g = geometry
        guard t.frequencies.count > 1 else { return }
        var values: [(Double, Double)] = []
        for c in bands.centers {
            guard c >= t.frequencies.first!, c <= t.frequencies.last! else { continue }
            var lo = 0, hi = t.frequencies.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if t.frequencies[m] < c { lo = m } else { hi = m } }
            let f0 = t.frequencies[lo], f1 = t.frequencies[hi]
            let w = f1 > f0 ? log(c / f0) / log(f1 / f0) : 0
            let v = Double(t.magnitudesDB[lo]) * (1 - w) + Double(t.magnitudesDB[hi]) * w
            values.append((c, v))
        }
        guard values.count > 1 else { return }
        var offset = 0.0
        if levels.count == bands.count {
            var liveSum = 0.0, tSum = 0.0, n = 0.0
            for (i, c) in bands.centers.enumerated() where c >= 250 && c <= 4000 && levels[i] > -150 {
                if let tv = values.first(where: { $0.0 == c })?.1 { liveSum += Double(levels[i]); tSum += tv; n += 1 }
            }
            if n > 0 { offset = (liveSum - tSum) / n }
        }
        var path = Path()
        for (k, (c, v)) in values.enumerated() {
            let p = CGPoint(x: g.x(c, plot), y: g.y(v + offset, plot))
            if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        context.stroke(path, with: .color(RTAStyle.target), lineWidth: 2)
    }
}

// MARK: - Icon rail

private struct RTAIconRail<Settings: View>: View {
    @ObservedObject var rta: RTA
    @Binding var showTraces: Bool
    @Binding var showSettings: Bool
    @ViewBuilder let settings: () -> Settings

    var body: some View {
        VStack(spacing: 4) {
            RailButton(icon: "gearshape", label: "Settings", active: showSettings) { showSettings.toggle() }
                .popover(isPresented: $showSettings, arrowEdge: .leading) { settings() }
            RailButton(icon: "waveform", label: "Spectro", active: false, enabled: false) {}
                .help("Spectrograph — coming in the next slice")
            RailButton(icon: "chart.bar.xaxis", label: "RTA", active: true) {}
            Divider().background(RTAStyle.hairline).padding(.vertical, 6).padding(.horizontal, 12)
            RailButton(icon: "camera", label: "Capture", active: false, enabled: rta.canCapture) {
                rta.capture()
                showTraces = true
            }
            .help("Freeze the current spectrum as a reference trace")
            RailButton(icon: "folder", label: "Traces", active: showTraces) { showTraces.toggle() }
            Spacer()
            RailButton(icon: rta.paused ? "play.fill" : "pause.fill",
                       label: rta.paused ? "Run" : "Pause", active: rta.paused) { rta.paused.toggle() }
                .padding(.bottom, 10)
        }
        .padding(.top, 10)
        .frame(maxHeight: .infinity)
        .background(RTAStyle.chrome)
    }
}

private struct RailButton: View {
    let icon: String
    let label: String
    let active: Bool
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 16, weight: .regular))
                Text(label).font(.system(size: 9, weight: .medium))
            }
            .foregroundColor(active ? RTAStyle.accent : (enabled ? RTAStyle.text : RTAStyle.dim.opacity(0.6)))
            .frame(width: 54, height: 46)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(hovering && enabled ? Color.white.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
    }
}

// MARK: - Settings popover

private struct RTASettings: View {
    @Binding var fftSize: Int
    @ObservedObject var rta: RTA
    let hasTarget: Bool
    @Binding var showTarget: Bool
    let onFFTChange: () -> Void
    let onLoadTarget: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("RTA settings").font(.headline)
            Picker("FFT size", selection: $fftSize) {
                ForEach([4096, 8192, 16384, 32768], id: \.self) { Text("\($0)").tag($0) }
            }
            .onChange(of: fftSize) { _ in onFFTChange() }
            Text("Bigger = finer low-end detail, slower to react. 16384 is a good default.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Toggle("Peak hold", isOn: $rta.peakHoldEnabled)
                Spacer()
                Button("Reset") { rta.resetPeakHold() }.disabled(!rta.peakHoldEnabled)
            }
            Divider()
            HStack {
                Toggle("Show target", isOn: $showTarget).disabled(!hasTarget)
                Spacer()
                Button("Load target…", action: onLoadTarget)
            }
            Text("The target is slid to match the live level between 250 Hz and 4 kHz, so only its shape matters.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Levels are dBFS. smARTA has no mic calibration yet, so they aren't dB SPL.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }
}

// MARK: - Traces panel

private struct RTATracesPanel: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var rta: RTA

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Show").frame(width: 44, alignment: .leading)
                Text("Name")
                Spacer()
                Text("Colour")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(RTAStyle.dim)
            .padding(.horizontal, 12)
            .frame(height: 38)
            Rectangle().fill(RTAStyle.hairline).frame(height: 1)

            if rta.traces.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "camera").font(.system(size: 22)).foregroundColor(RTAStyle.dim)
                    Text("No traces yet.\nHit Capture to freeze the current spectrum.")
                        .font(RTAStyle.small)
                        .foregroundColor(RTAStyle.dim)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if offscreen {
                rows.frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView { rows }
            }

            Rectangle().fill(RTAStyle.hairline).frame(height: 1)
            if offscreen {
                HStack {
                    Text("Average shown").foregroundColor(RTAStyle.text)
                    Spacer()
                    Label("Clear", systemImage: "trash").foregroundColor(RTAStyle.target)
                }
                .font(RTAStyle.small)
                .padding(.horizontal, 12)
                .frame(height: 40)
            } else {
            HStack {
                Button("Average shown") { rta.averageShown() }
                    .disabled(!rta.canAverage)
                    .help("Power-average the traces that are switched on into a new trace")
                Spacer()
                Button(role: .destructive) { rta.deleteAll() } label: { Label("Clear", systemImage: "trash") }
                    .disabled(rta.traces.isEmpty)
            }
            .buttonStyle(.borderless)
            .font(RTAStyle.small)
            .padding(.horizontal, 12)
            .frame(height: 40)
            }
        }
        .background(Color(white: 0.055))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(rta.traces) { trace in
                TraceRow(trace: trace, rta: rta)
                Rectangle().fill(RTAStyle.hairline).frame(height: 1).padding(.leading, 12)
            }
        }
    }
}

private struct TraceRow: View {
    @Environment(\.rtaOffscreen) private var offscreen
    let trace: RTATrace
    @ObservedObject var rta: RTA
    @State private var name = ""
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if offscreen {
                Capsule().fill(trace.shown ? RTAStyle.mintEdge : Color.white.opacity(0.2))
                    .frame(width: 26, height: 15)
                    .overlay(Circle().fill(.white).padding(2), alignment: trace.shown ? .trailing : .leading)
                    .frame(width: 36, alignment: .leading)
                Text(trace.name).font(RTAStyle.small)
                    .foregroundColor(trace.shown ? RTAStyle.text : RTAStyle.dim)
            } else {
            Toggle("", isOn: Binding(get: { trace.shown }, set: { rta.setShown(trace.id, $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(RTAStyle.mintEdge)
                .labelsHidden()
                .frame(width: 36, alignment: .leading)
            TextField("Name", text: $name, onCommit: { rta.rename(trace.id, name) })
                .textFieldStyle(.plain)
                .font(RTAStyle.small)
                .foregroundColor(trace.shown ? RTAStyle.text : RTAStyle.dim)
            }
            Spacer(minLength: 4)
            if hovering {
                Button { rta.delete(trace.id) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundColor(RTAStyle.dim)
                    .help("Delete this trace")
            }
            Button { rta.cycleColor(trace.id) } label: {
                RoundedRectangle(cornerRadius: 3).fill(trace.color).frame(width: 26, height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.2), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Click to change colour")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .onAppear { name = trace.name }
        .onHover { hovering = $0 }
    }
}
