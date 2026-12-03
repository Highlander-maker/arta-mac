import SwiftUI
import ArtaDSP

// MARK: - Style
//
// Laid out like the analyser people know from FOH (Smaart), dressed in the
// smARTA theme (see Theme.swift): a blue-black well, a see-through teal live
// spectrum under a glowing edge, pastel reference traces, quiet type.
// Every line is drawn on whole device pixels (see `Crisp`) so it stays sharp on
// a 1x external monitor as well as Retina.

enum RTAStyle {
    static let plotBG = Theme.well
    static let chrome = Theme.panel
    static let chromeRaised = Theme.panelRaised
    static let hairline = Theme.hairline
    static let grid = Theme.grid
    static let gridStrong = Theme.gridStrong
    static let plotFrame = Theme.edge
    static let text = Theme.ink
    static let dim = Theme.inkDim
    /// Live spectrum: see-through teal fill under a glowing teal edge.
    static let mint = Theme.teal
    static let mintEdge = Theme.teal
    /// Meters and "good" states.
    static let green = Theme.teal
    static let greenText = Theme.tealSoft
    /// Warm middle zone: close to a limit.
    static let accent = Theme.warn
    static let target = Theme.hot
    static let peakHold = Theme.reference.opacity(0.70)
    static let crosshair = Theme.reference.opacity(0.28)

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
    @AppStorage("rta.showWaterfall") private var showWaterfall = false

    private var target: FRCurve? { model.overlays.last(where: \.isTarget) }

    var body: some View {
        RTAPanelBody(rta: model.rta, averaging: $model.rtaAveraging, fftSize: $model.rtaFFTSize,
                     target: target, showTraces: $showTraces, showSettings: $showSettings,
                     showTarget: $showTarget, dbTop: $dbTop, dbRange: $dbRange,
                     showWaterfall: $showWaterfall,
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
    @Binding var showWaterfall: Bool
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
                // One RTAPlot in the same place either way, so its hover and
                // zoom state survive switching the waterfall on and off.
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        RTAPlot(rta: rta, target: showTarget ? target : nil,
                                dbTop: $dbTop, dbRange: $dbRange)
                            .frame(height: showWaterfall ? max(geo.size.height * 0.6, 160) : geo.size.height)
                        if showWaterfall {
                            Rectangle().fill(RTAStyle.hairline).frame(height: 1)
                            RTAWaterfall(bands: rta.bands, history: rta.history,
                                         version: rta.historyVersion,
                                         dbTop: dbTop, dbRange: dbRange)
                                .equatable()
                        }
                    }
                }
            }
            if showTraces {
                Rectangle().fill(RTAStyle.hairline).frame(width: 1)
                RTATracesPanel(rta: rta)
                    .frame(width: 256)
                    .transition(.move(edge: .trailing))
            }
            Rectangle().fill(RTAStyle.hairline).frame(width: 1)
            RTAIconRail(rta: rta, showTraces: $showTraces, showSettings: $showSettings,
                        showWaterfall: $showWaterfall) {
                RTASettings(fftSize: $fftSize, rta: rta,
                            hasTarget: target != nil, showTarget: $showTarget,
                            onFFTChange: onRestart, onLoadTarget: onLoadTarget)
            }
            .frame(width: 64)
        }
        .environment(\.colorScheme, .dark)
        .smartaPanel(radius: 12, fill: RTAStyle.chrome)
        .animation(.easeOut(duration: 0.18), value: showTraces)
        .animation(.easeOut(duration: 0.18), value: showWaterfall)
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
                .font(Theme.display(38))
                .foregroundColor(rta.overallDB > -3 ? Theme.hot : RTAStyle.greenText)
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

/// Vertical bar meter, −60…0 dBFS: teal, amber from −12, red from −3, with a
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
        context.fill(Path(track), with: .color(Theme.panelRaised))
        // Fill: three solid zones with hard, pixel-aligned joins.
        if level > floor {
            let zones: [(Float, Float, Color)] = [(floor, -12, RTAStyle.green), (-12, -3, RTAStyle.accent),
                                                  (-3, 0, RTAStyle.target)]
            for (lo, hi, color) in zones where level > lo {
                let top = c.edge(y(Swift.min(level, hi))), bottom = c.edge(y(lo))
                let r = CGRect(x: track.minX, y: top, width: track.width, height: bottom - top)
                // Soft glow either side of the lit bar.
                context.fill(Path(r.insetBy(dx: -4, dy: 0)), with: .color(color.opacity(0.10)))
                context.fill(Path(r), with: .linearGradient(
                    Gradient(colors: [color, color.opacity(0.55)]),
                    startPoint: CGPoint(x: r.midX, y: top), endPoint: CGPoint(x: r.midX, y: y(floor))))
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
        context.fill(Path(roundedRect: bg, cornerRadius: 5), with: .color(Theme.void.opacity(0.88)))
        context.draw(resolved, at: at, anchor: right ? .trailing : .leading)
    }
}

/// Axis mapping for the RTA: fixed 20 Hz–20 kHz log axis, adjustable dB window,
/// and margins for the axis labels.
// MARK: - Waterfall

/// The last ~6 s of the spectrum as stacked lines (after the ENORD look):
/// newest at the front in glowing teal, older rows stepping back and fading.
/// Each row is filled with the well colour underneath, so it hides the rows
/// behind it like a real 3D waterfall. The front row shares the RTA's
/// frequency axis, so a peak lines up with the plot above.
///
/// Equatable on the history version: it redraws when a row arrives (8 a
/// second), not on every RTA frame.
struct RTAWaterfall: View, Equatable {
    @Environment(\.displayScale) private var scale
    let bands: OctaveBandSet
    let history: [[Float]]
    let version: Int
    let dbTop: Double
    let dbRange: Double

    static func == (a: Self, b: Self) -> Bool {
        a.version == b.version && a.dbTop == b.dbTop && a.dbRange == b.dbRange && a.bands == b.bands
    }

    private static let freqLabels: [(Double, String)] = [
        (31.5, "31.5"), (63, "63"), (125, "125"), (250, "250"), (500, "500"),
        (1000, "1k"), (2000, "2k"), (4000, "4k"), (8000, "8k"), (16000, "16k"),
    ]

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .background(RTAStyle.plotBG)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let c = Crisp(scale: scale)
        let front = CGRect(x: RTAGeometry.left, y: 10,
                           width: max(size.width - RTAGeometry.left - RTAGeometry.right, 1),
                           height: max(size.height - 10 - 22, 1))
        let rows = history
        let depth = front.height * 0.50          // how far back the oldest row sits
        let ampFront = front.height - depth      // height of a full-scale front row
        let lo = dbTop - dbRange

        func frac(_ f: Double) -> CGFloat {
            CGFloat(log10(f / RTAGeometry.fLow) / log10(RTAGeometry.fHigh / RTAGeometry.fLow))
        }
        // t: 0 = front (now), 1 = back (oldest). Back rows narrow and shift right.
        func x(_ f: Double, _ t: CGFloat) -> CGFloat {
            front.minX + t * front.width * 0.08 + frac(f) * front.width * (1 - 0.14 * t)
        }
        func base(_ t: CGFloat) -> CGFloat { front.maxY - t * depth }
        func lift(_ db: Float, _ t: CGFloat) -> CGFloat {
            let v = CGFloat(min(max((Double(db) - lo) / dbRange, 0), 1))
            return v * ampFront * (1 - 0.30 * t)
        }

        // Floor guides from each frequency at the front to the same one at the back.
        for (f, label) in Self.freqLabels {
            var p = Path()
            p.move(to: CGPoint(x: x(f, 0), y: base(0)))
            p.addLine(to: CGPoint(x: x(f, 1), y: base(1)))
            ctx.stroke(p, with: .color(RTAStyle.grid), lineWidth: c.pixel)
            c.text(ctx, Text(label).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: x(f, 0), y: front.maxY + 11), anchor: .center)
        }
        c.text(ctx, Text("now").font(RTAStyle.tiny).foregroundColor(Theme.tealSoft),
               at: CGPoint(x: front.minX - 6, y: base(0)), anchor: .trailing)

        guard !rows.isEmpty else {
            c.text(ctx, Text("Waterfall fills in as the RTA runs").font(RTAStyle.small)
                        .foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: front.midX, y: front.midY), anchor: .center)
            return
        }

        // Oldest first, so newer rows paint over (and hide) the ones behind.
        let n = CGFloat(max(RTA.historyRows - 1, 1))
        for (k, row) in rows.enumerated() {
            guard row.count == bands.count else { continue }
            let age = rows.count - 1 - k
            let t = CGFloat(age) / n
            let b = base(t)
            var line = Path()
            var first: CGPoint?
            var last: CGPoint?
            for i in 0..<bands.count where row[i] > -150 {
                let f = bands.centers[i]
                guard f >= RTAGeometry.fLow, f <= RTAGeometry.fHigh else { continue }
                let p = CGPoint(x: x(f, t), y: b - lift(row[i], t))
                if first == nil { line.move(to: p); first = p } else { line.addLine(to: p) }
                last = p
            }
            guard let first, let last else { continue }
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: b))
            area.addLine(to: CGPoint(x: first.x, y: b))
            area.closeSubpath()
            ctx.fill(area, with: .color(RTAStyle.plotBG))
            if age == 0 {
                Glow.fill(ctx, area, color: Theme.teal, in: CGRect(x: front.minX, y: b - ampFront,
                                                                    width: front.width, height: ampFront),
                          top: 0.22, bottom: 0.02)
                Glow.stroke(ctx, line, color: Theme.teal, width: 1.6)
            } else {
                // Fade with age, and blend from teal toward violet at the back.
                let opacity = 0.85 - 0.72 * Double(t)
                ctx.stroke(line, with: .color(Self.tealToViolet(Double(t)).opacity(opacity)),
                           style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            }
        }

        // Drawn last so the rows can't cover it.
        let seconds = Double(RTA.historyRows) * RTA.historyInterval
        c.text(ctx, Text(String(format: "LAST %.0f S", seconds)).font(.system(size: 9, weight: .semibold))
                    .foregroundColor(RTAStyle.dim),
               at: CGPoint(x: front.minX, y: front.minY + 2), anchor: .leading)
    }

    /// Straight RGB blend between the theme's teal (t = 0) and violet (t = 1).
    private static func tealToViolet(_ t: Double) -> Color {
        let a = (r: 0x3F / 255.0, g: 0xE3 / 255.0, b: 0xC4 / 255.0)
        let z = (r: 0xA2 / 255.0, g: 0x7D / 255.0, b: 0xFF / 255.0)
        let u = min(max(t, 0), 1)
        return Color(.sRGB, red: a.r + (z.r - a.r) * u, green: a.g + (z.g - a.g) * u,
                     blue: a.b + (z.b - a.b) * u)
    }
}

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
            Glow.fill(inner, fillPath(t.levelsDB, plot, c), color: t.color, in: plot, top: 0.20, bottom: 0.02)
        }
        if levels.count == bands.count {
            // See-through teal, strongest near the top of the plot, so the grid
            // and any reference trace still read through it.
            Glow.fill(inner, fillPath(levels, plot, c), color: RTAStyle.mint, in: plot, top: 0.42, bottom: 0.05)
        }
        // Outlines on top: a reference stays visible even where it sits under the live fill.
        for t in shownTraces {
            inner.stroke(edgePath(t.levelsDB, plot, c), with: .color(t.color),
                         style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
        if levels.count == bands.count {
            // The live edge glows (Slate-style): wide faint strokes under a sharp one.
            Glow.stroke(inner, edgePath(levels, plot, c), color: RTAStyle.mintEdge, width: 1.75)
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
    @Binding var showWaterfall: Bool
    @ViewBuilder let settings: () -> Settings

    var body: some View {
        VStack(spacing: 4) {
            RailButton(icon: "gearshape", label: "Settings", active: showSettings) { showSettings.toggle() }
                .popover(isPresented: $showSettings, arrowEdge: .leading) { settings() }
            RailButton(icon: "water.waves", label: "Waterfall", active: showWaterfall) { showWaterfall.toggle() }
                .help("Show the last few seconds as a waterfall under the RTA: what rings on, what passes")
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
        .background(Theme.void)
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
