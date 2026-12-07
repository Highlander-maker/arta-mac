import SwiftUI
import ArtaDSP

/// Loudness tab: EBU R 128 meter on the console feed beside a dB(A) Leq meter
/// on the measurement mic — the Digby & Hill (IoA 2024) setup for live events,
/// where the loudness meter tells you where the 15-minute Leq is heading
/// before the Leq itself can.
struct LoudnessPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        LoudnessPanelBody(monitor: model.loudness)
            .padding(8)
            // One tap on the input at a time, same as the RTA: meter while visible.
            .onAppear { model.startLoudness() }
            .onDisappear { model.stopLoudness() }
    }
}

// MARK: - Formatting

enum LoudFmt {
    static func lufs(_ v: Double?) -> String {
        guard let v else { return "—" }
        return v <= -70 ? "−inf" : minus(String(format: "%.1f", v))
    }
    /// A real minus sign: the hyphen-minus looks like a dash in proportional type.
    static func minus(_ s: String) -> String { s.replacingOccurrences(of: "-", with: "−") }
    static func signed(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return minus(String(format: "%+.1f", v))
    }
    /// Colour for a level `rel` LU from target, matching the bars: over, inside
    /// the ±1 LU window, or `under` it.
    static func zoneColor(_ rel: Double, under: Color) -> Color {
        rel > 1 ? RTAStyle.target : rel >= -1 ? RTAStyle.accent : under
    }
    static func duration(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - Body (AppModel-free, so it can be rendered offscreen)

struct LoudnessPanelBody: View {
    @ObservedObject var monitor: LoudnessMonitor
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            LoudnessTopBar(monitor: monitor, showSettings: $showSettings)
            hairlineH
            HStack(spacing: 0) {
                LoudnessBars(monitor: monitor)
                    .frame(minWidth: 250, maxWidth: .infinity)
                hairlineV
                ProgramReadouts(monitor: monitor)
                    .frame(width: 190)
                hairlineV
                MicReadouts(monitor: monitor)
                    .frame(width: 270)
            }
            // The bars get the height; the history takes what it needs.
            .frame(minHeight: 320, maxHeight: .infinity)
            .layoutPriority(1)
            hairlineH
            LoudnessHistory(monitor: monitor)
                .frame(minHeight: 170, maxHeight: 230)
        }
        .environment(\.colorScheme, .dark)
        .smartaPanel(radius: 12, fill: RTAStyle.chrome)
    }

    private var hairlineH: some View { Rectangle().fill(RTAStyle.hairline).frame(height: 1) }
    private var hairlineV: some View { Rectangle().fill(RTAStyle.hairline).frame(width: 1) }
}

// MARK: - Top bar

struct LoudnessTopBar: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var monitor: LoudnessMonitor
    @Binding var showSettings: Bool

    var body: some View {
        HStack(spacing: 14) {
            chip("FEED", monitor.programStereo
                 ? "In \(monitor.programFirstChannel + 1)–\(monitor.programFirstChannel + 2)"
                 : "In \(monitor.programFirstChannel + 1) (dual mono)")
            chip("MIC", monitor.micEnabled ? "In \(monitor.micChannel + 1)" : "off")
            chip("TARGET", String(format: "%.0f LUFS", monitor.targetLUFS))
            chip("SCALE", monitor.wideScale ? "EBU +18" : "EBU +9")
            if let rate = monitor.snapshot?.sampleRate {
                chip("RATE", String(format: "%.1f kHz", rate / 1000))
            }
            Spacer()
            if let err = monitor.error {
                Text(err).font(RTAStyle.small).foregroundColor(RTAStyle.target).lineLimit(2)
            }
            if offscreen {
                drawnButton("Settings", "slider.horizontal.3")
            } else {
            Button {
                showSettings.toggle()
            } label: {
                Label("Settings", systemImage: "slider.horizontal.3")
            }
            .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                LoudnessSettings(monitor: monitor)
            }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func chip(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            Text(value).font(RTAStyle.readout).foregroundColor(RTAStyle.text)
        }
    }
}

// MARK: - Bar meters

/// True peak, Momentary, Short-term and Integrated as bars: the picture first,
/// numbers second (J. Digby's advice; the behaviour follows MeterMaid, which his
/// site recommends).
///
/// M, S and I share the EBU scale in LU around the target (+9 runs −18…+9, +18
/// runs −36…+18, EBU Tech 3341). Colour says where you are: under the window,
/// within ±1 LU of target, or over it. True peak has its own dBTP scale with the
/// R 128 ceiling at −1. M and TP carry a peak-hold marker and their numbers read
/// the marker; the S and I numbers are the live values. While metering, the bars
/// glide at the display's frame rate between the 10 Hz readings.
struct LoudnessBars: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var monitor: LoudnessMonitor
    @State private var glide = Glide(rise: 0.03, fall: 0.09)

    var body: some View {
        let s = monitor.snapshot
        let peaks = s?.truePeakRecent ?? []
        let values: [Float] = [Self.level(s?.momentary), Self.level(s?.shortTerm), Self.level(s?.integrated)]
            + (peaks.isEmpty ? [-200] : peaks.map { Self.level($0) })
        Group {
            if monitor.running && !offscreen {
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in draw(ctx, size, glide.step(toward: values, at: tl.date)) }
                }
            } else {
                Canvas { ctx, size in draw(ctx, size, values) }
            }
        }
        .padding(.vertical, 6)
    }

    /// -200 = no reading, which Glide jumps to rather than eases.
    private static func level(_ x: Double?) -> Float {
        x.flatMap { $0.isFinite ? Float($0) : nil } ?? -200
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ values: [Float]) {
        let c = Crisp(scale: scale)
        let s = monitor.snapshot
        let now = InputHeartbeat.now
        let target = monitor.targetLUFS
        let top = monitor.wideScale ? 18.0 : 9.0
        let bottom = monitor.wideScale ? -36.0 : -18.0
        let step = monitor.wideScale ? 6.0 : 3.0
        let tpTop = 3.0, tpBottom = -36.0
        let truePeaks = Array(values.dropFirst(3))

        let topPad: CGFloat = 36, botPad: CGFloat = 20
        let h = size.height - topPad - botPad
        let tpLabelW: CGFloat = 26, tpW: CGFloat = 14, tpGap: CGFloat = 3
        let groupGap: CGFloat = 14, luLabelW: CGFloat = 26, barGap: CGFloat = 10
        let tpTotal = CGFloat(truePeaks.count) * tpW + CGFloat(truePeaks.count - 1) * tpGap
        let fixed = tpLabelW + tpTotal + groupGap + luLabelW + 2 * barGap
        let barW = max(30, min(140, (size.width - fixed - 20) / 3))
        let x0 = max(6, (size.width - fixed - 3 * barW) / 2)
        let tpX = x0 + tpLabelW
        let luX = tpX + tpTotal + groupGap + luLabelW
        let luEnd = luX + 3 * barW + 2 * barGap

        func yLU(_ v: Double) -> CGFloat {
            topPad + CGFloat((top - min(max(v, bottom), top)) / (top - bottom)) * h
        }
        func yTP(_ v: Double) -> CGFloat {
            topPad + CGFloat((tpTop - min(max(v, tpBottom), tpTop)) / (tpTop - tpBottom)) * h
        }
        func well(_ x: CGFloat, _ w: CGFloat) {
            ctx.fill(Path(c.rect(CGRect(x: x, y: topPad, width: w, height: h))), with: .color(RTAStyle.plotBG))
        }
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ color: Color = RTAStyle.dim,
                   font: Font = RTAStyle.tiny, anchor: UnitPoint = .center) {
            c.text(ctx, Text(LoudFmt.minus(text)).font(font).foregroundColor(color),
                   at: CGPoint(x: x, y: y), anchor: anchor)
        }
        // One bar in colour zones, clipped to the level, edges on whole pixels.
        func fill(_ x: CGFloat, _ w: CGFloat, _ value: Double, floor: Double,
                  zones: [(Double, Double, Color)], y: (Double) -> CGFloat) {
            for (lo, hi, color) in zones where value > lo {
                let yt = c.edge(y(min(value, hi))), yb = c.edge(y(lo))
                let r = CGRect(x: c.edge(x), y: yt, width: c.edge(x + w) - c.edge(x), height: max(0, yb - yt))
                ctx.fill(Path(r.insetBy(dx: -3, dy: 0)), with: .color(color.opacity(0.08)))
                ctx.fill(Path(r), with: .linearGradient(
                    Gradient(colors: [color, color.opacity(0.6)]),
                    startPoint: CGPoint(x: r.midX, y: yt), endPoint: CGPoint(x: r.midX, y: y(floor))))
            }
        }

        for i in truePeaks.indices { well(tpX + CGFloat(i) * (tpW + tpGap), tpW) }
        for i in 0..<3 { well(luX + CGFloat(i) * (barW + barGap), barW) }

        // Scales.
        for db in stride(from: 0.0, through: tpBottom, by: -6) {
            label(String(format: "%.0f", db), tpX - 6, yTP(db), anchor: .trailing)
            c.hLine(ctx, y: yTP(db), from: tpX - 3, to: tpX + tpTotal + 3, color: RTAStyle.grid)
        }
        // The ±1 LU window, behind the bars' grid.
        ctx.fill(Path(CGRect(x: luX - 4, y: yLU(1), width: luEnd - luX + 8, height: yLU(-1) - yLU(1))),
                 with: .color(RTAStyle.accent.opacity(0.14)))
        var lu = top
        while lu >= bottom - 0.001 {
            label(lu == 0 ? "0" : String(format: "%+.0f", lu), luX - 6, yLU(lu),
                  lu == 0 ? RTAStyle.text : RTAStyle.dim, anchor: .trailing)
            c.hLine(ctx, y: yLU(lu), from: luX - 4, to: luEnd + 4, color: RTAStyle.grid)
            lu -= step
        }

        // True peak.
        for (i, v) in truePeaks.enumerated() where v > -150 {
            let x = tpX + CGFloat(i) * (tpW + tpGap)
            fill(x, tpW, Double(v), floor: tpBottom,
                 zones: [(tpBottom, -6, RTAStyle.green), (-6, -1, RTAStyle.accent), (-1, tpTop, RTAStyle.target)],
                 y: yTP)
        }
        var heldTP = -Double.infinity
        for (i, hold) in monitor.truePeakHold.enumerated() where i < truePeaks.count {
            let v = hold.value(at: now)
            heldTP = max(heldTP, v)
            guard v > tpBottom else { continue }
            let x = tpX + CGFloat(i) * (tpW + tpGap)
            c.hLine(ctx, y: yTP(v), from: x, to: x + tpW,
                    color: v > -1 ? RTAStyle.target : .white, pixels: 2 * c.scale)
        }
        c.hLine(ctx, y: yTP(-1), from: tpX - 3, to: tpX + tpTotal + 3, color: RTAStyle.target, pixels: c.scale)
        label(heldTP > tpBottom ? String(format: "%.1f", heldTP) : "—", tpX + tpTotal / 2, topPad - 22,
              heldTP > -1 ? RTAStyle.target : RTAStyle.text, font: RTAStyle.readout)
        label("TP", tpX + tpTotal / 2, size.height - botPad / 2)

        // Momentary, Short-term, Integrated.
        let heldM = monitor.momentaryHold.value(at: now)
        let numbers: [Double?] = [heldM.isFinite && heldM > -70 ? heldM : nil, s?.shortTerm, s?.integrated]
        // Narrow window: smaller numbers and bare names, so neighbours don't collide.
        let narrow = barW < 64
        let names = narrow ? ["M", "S", "I"]
            : ["M  400 ms", "S  3 s", "I  " + (s.map { LoudFmt.duration($0.integratedSeconds) } ?? "—")]
        for i in 0..<3 {
            let x = luX + CGFloat(i) * (barW + barGap)
            if values[i] > -70 {
                fill(x, barW, Double(values[i]) - target, floor: bottom,
                     zones: [(bottom, -1, RTAStyle.green), (-1, 1, RTAStyle.accent), (1, top, RTAStyle.target)],
                     y: yLU)
            }
            let n = numbers[i].flatMap { $0 > -70 ? $0 : nil }
            let color = n.map { LoudFmt.zoneColor($0 - target, under: RTAStyle.text) } ?? RTAStyle.dim
            label(LoudFmt.lufs(numbers[i]), x + barW / 2, topPad - 20, color,
                  font: Theme.display(min(i == 1 ? 24 : 19, barW * (i == 1 ? 0.38 : 0.31))))
            label(names[i], x + barW / 2, size.height - botPad / 2, i == 1 ? RTAStyle.text : RTAStyle.dim)
        }
        if heldM > bottom + target {
            c.hLine(ctx, y: yLU(heldM - target), from: luX, to: luX + barW, color: .white, pixels: 2 * c.scale)
        }

        // Target line.
        c.hLine(ctx, y: yLU(0), from: luX - 6, to: luEnd + 6, color: .white.opacity(0.9), pixels: 2 * c.scale)
    }
}

// MARK: - Program readouts

/// The numbers that aren't a bar: how far the show so far is from target, and
/// the maxima.
struct ProgramReadouts: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var monitor: LoudnessMonitor

    var body: some View {
        let s = monitor.snapshot
        let t = monitor.targetLUFS
        let integrated = s?.integrated.flatMap { $0 > -70 ? $0 : nil }
        VStack(alignment: .leading, spacing: 10) {
            Text("CONSOLE FEED — R 128").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            if monitor.programClipHeld {
                loudWarning("FEED CLIPPING")
            } else if monitor.feedSilent {
                loudWarning("FEED SILENT — check In \(monitor.programFirstChannel + 1)")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("TO TARGET (integrated)").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
                Text(integrated.map { LoudFmt.signed(t - $0) + " dB" } ?? "—")
                    .font(Theme.display(28))
                    .foregroundColor(integrated.map { LoudFmt.zoneColor($0 - t, under: RTAStyle.greenText) }
                                     ?? RTAStyle.dim)
                Text(integrated.map { abs($0 - t) <= 1 ? "on target" : ($0 > t ? "turn down" : "turn up") } ?? " ")
                    .font(RTAStyle.readout).foregroundColor(RTAStyle.dim)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                stat("LRA", s?.range.map { String(format: "%.1f LU", $0) } ?? "—")
                stat("MAX M", s.map { LoudFmt.lufs($0.maxMomentary.isFinite ? $0.maxMomentary : nil) } ?? "—")
                stat("MAX S", s.map { LoudFmt.lufs($0.maxShortTerm.isFinite ? $0.maxShortTerm : nil) } ?? "—")
                stat("MAX TP", truePeakText(s?.truePeakMax ?? []),
                     color: (s?.truePeakMax.max() ?? -100) > -1 ? RTAStyle.target : RTAStyle.text)
            }
            HStack(spacing: 8) {
                if offscreen {
                    drawnButton(monitor.isIntegrating ? "Pause" : "Resume",
                                monitor.isIntegrating ? "pause.fill" : "record.circle")
                    drawnButton("Reset", "arrow.counterclockwise")
                } else {
                    Button {
                        monitor.toggleIntegrating()
                    } label: {
                        Label(monitor.isIntegrating ? "Pause" : "Resume",
                              systemImage: monitor.isIntegrating ? "pause.fill" : "record.circle")
                    }
                    Button(role: .destructive) {
                        monitor.resetIntegration()
                    } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .controlSize(.small)
            if !monitor.isIntegrating {
                Text("PAUSED: integrated, LRA and maxima are frozen")
                    .font(RTAStyle.tiny).foregroundColor(RTAStyle.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if monitor.hasGap {
                Text("Integrated has gaps: metering stopped (tab change, sweep or input restart)")
                    .font(RTAStyle.tiny).foregroundColor(RTAStyle.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func truePeakText(_ tp: [Double]) -> String {
        guard !tp.isEmpty else { return "—" }
        return tp.map { $0.isFinite ? LoudFmt.minus(String(format: "%.1f", $0)) : "−inf" }
            .joined(separator: " / ")
    }

    private func stat(_ label: String, _ value: String, color: Color = RTAStyle.text) -> some View {
        GridRow {
            Text(label).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            Text(value).font(RTAStyle.readout).foregroundColor(color)
        }
    }
}

/// Drawn stand-in for a small bordered button: ImageRenderer can't draw AppKit
/// controls, so preview renders use this. Never shown in the running app.
func drawnButton(_ title: String, _ icon: String) -> some View {
    Label(title, systemImage: icon)
        .font(.system(size: 11))
        .foregroundColor(RTAStyle.text)
        .padding(.horizontal, 8).frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.14)))
}

func loudWarning(_ text: String) -> some View {
    Text(text)
        .font(.system(size: 10, weight: .bold))
        .foregroundColor(.white)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(RTAStyle.target))
}

// MARK: - Mic readouts

struct MicReadouts: View {
    @ObservedObject var monitor: LoudnessMonitor

    var body: some View {
        let r = monitor.snapshot?.mic
        let off = monitor.micOffsetDB
        let unit = off == nil ? "dBFS" : "dB"
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(off == nil ? "MIC — UNCALIBRATED" : "MIC — SOUND LEVEL")
                    .font(RTAStyle.tiny)
                    .foregroundColor(off == nil ? RTAStyle.accent : RTAStyle.dim)
                Spacer()
                if monitor.micClipHeld { loudWarning("MIC CLIPPING") }
            }
            if !monitor.micEnabled {
                Text("Mic metering is off. Turn it on in Settings to show dB(A) beside the loudness.")
                    .font(RTAStyle.small).foregroundColor(RTAStyle.dim)
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("LAeq,15min (rolling)").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(level(r?.laeqLong, off))
                            .font(Theme.display(44))
                            .foregroundColor(limitColor(r?.laeqLong, off))
                        Text(off == nil ? "dBFS A" : "dB(A)").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
                    }
                    Text(coverage(r)).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
                    if let headroom = headroom(r?.laeqLong, off) {
                        Text(headroom).font(RTAStyle.readout).foregroundColor(limitColor(r?.laeqLong, off))
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    row("LAeq 1 s", level(r?.laeq1s, off), unit)
                    row("LAeq,1min", level(r?.laeqShort, off), unit)
                    row("LCeq,15min", level(r?.lceqLong, off), unit)
                    row("C − A (15 min)", diff(r), "dB")
                    row("LAeq since reset", level(r?.laeqTotal, off),
                        r.map { "\(unit) · " + LoudFmt.duration($0.totalSeconds) } ?? unit)
                }
                if off == nil {
                    Text("Numbers are dBFS until the mic is calibrated (Settings → Calibrate).")
                        .font(RTAStyle.tiny).foregroundColor(RTAStyle.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
    }

    private func level(_ v: Double?, _ off: Double?) -> String {
        guard let v, v.isFinite, v > -150 else { return "—" }
        return LoudFmt.minus(String(format: "%.1f", v + (off ?? 0)))
    }

    private func diff(_ r: SoundLevelMeter.Reading?) -> String {
        guard let a = r?.laeqLong, let c = r?.lceqLong, a.isFinite, c.isFinite else { return "—" }
        return String(format: "%.1f", c - a)
    }

    private func coverage(_ r: SoundLevelMeter.Reading?) -> String {
        guard let r else { return " " }
        let need = 900
        return r.longCoveredSeconds >= need
            ? "full 15 min window"
            : "window filling: \(LoudFmt.duration(Double(r.longCoveredSeconds))) of 15:00"
    }

    private func headroom(_ v: Double?, _ off: Double?) -> String? {
        guard let v, let off, v.isFinite else { return nil }
        let d = monitor.limitDB - (v + off)
        return d >= 0 ? String(format: "%.1f dB under the %.0f dB limit", d, monitor.limitDB)
                      : String(format: "%.1f dB OVER the %.0f dB limit", -d, monitor.limitDB)
    }

    private func limitColor(_ v: Double?, _ off: Double?) -> Color {
        guard let v, let off, v.isFinite else { return RTAStyle.text }
        let d = monitor.limitDB - (v + off)
        return d < 0 ? RTAStyle.target : d < 2 ? RTAStyle.accent : RTAStyle.text
    }

    private func row(_ label: String, _ value: String, _ unit: String) -> some View {
        GridRow {
            Text(label).font(RTAStyle.small).foregroundColor(RTAStyle.dim)
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundColor(RTAStyle.text)
                .gridColumnAlignment(.trailing)
            Text(unit).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
        }
    }
}

// MARK: - History

/// Last 15 minutes: short-term loudness (amber, left axis, LUFS) and LAeq 1 s
/// (cyan, right axis, dB). The axes are offset by the PA calibration — target
/// LUFS sits level with the dB(A) the PA was set to give at that loudness — so
/// if the system is calibrated the two traces should track each other.
struct LoudnessHistory: View {
    @Environment(\.displayScale) private var scale
    @ObservedObject var monitor: LoudnessMonitor

    var body: some View {
        let pts = monitor.history
        let target = monitor.targetLUFS
        let top = target + (monitor.wideScale ? 18 : 9)
        let bottom = target + (monitor.wideScale ? -36 : -18)
        let shift = monitor.paReferenceDB - target   // dB(A) = LUFS + shift
        let off = monitor.micOffsetDB
        let limit = monitor.limitDB
        let cyan = Theme.violet   // mic dB(A): the second axis
        Canvas { ctx, size in
            let c = Crisp(scale: scale)
            let left: CGFloat = 48, right: CGFloat = 52, topPad: CGFloat = 18, botPad: CGFloat = 18
            let well = c.rect(CGRect(x: left, y: topPad, width: size.width - left - right,
                                     height: size.height - topPad - botPad))
            let w = well.width, h = well.height
            func y(_ lufs: Double) -> CGFloat {
                well.minY + CGFloat((top - min(max(lufs, bottom), top)) / (top - bottom)) * h
            }
            ctx.fill(Path(well), with: .color(RTAStyle.plotBG))

            // Grid + both axes.
            let step = monitor.wideScale ? 6.0 : 3.0
            var v = bottom
            while v <= top + 0.001 {
                let yy = y(v)
                c.hLine(ctx, y: yy, from: well.minX, to: well.maxX,
                        color: v == target ? RTAStyle.gridStrong : RTAStyle.grid)
                c.text(ctx, Text(LoudFmt.minus(String(format: "%.0f", v))).font(RTAStyle.tiny)
                            .foregroundColor(Theme.tealSoft),
                       at: CGPoint(x: well.minX - 6, y: yy), anchor: .trailing)
                if off != nil {
                    c.text(ctx, Text(String(format: "%.0f", v + shift)).font(RTAStyle.tiny).foregroundColor(cyan),
                           at: CGPoint(x: well.maxX + 6, y: yy), anchor: .leading)
                }
                v += step
            }
            // Minute ticks along the bottom.
            for m in stride(from: 1, to: 15, by: 1) {
                let xx = well.maxX - CGFloat(m) / 15 * w
                c.vLine(ctx, x: xx, from: well.minY, to: well.maxY,
                        color: m % 5 == 0 ? RTAStyle.grid : RTAStyle.grid.opacity(0.45))
            }
            c.text(ctx, Text("LUFS (S)").font(RTAStyle.tiny).foregroundColor(Theme.tealSoft),
                   at: CGPoint(x: well.minX, y: 8), anchor: .leading)
            c.text(ctx, Text(off == nil ? "calibrate the mic to overlay dB(A)"
                                        : LoudFmt.minus(String(format: "dB(A), LAeq 1 s · %.0f LUFS = %.0f dB(A)",
                                                               target, monitor.paReferenceDB)))
                        .font(RTAStyle.tiny).foregroundColor(cyan),
                   at: CGPoint(x: well.maxX, y: 8), anchor: .trailing)
            c.text(ctx, Text("−15 min").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: well.minX, y: size.height - 8), anchor: .leading)
            c.text(ctx, Text("−10").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: well.maxX - w * 10 / 15, y: size.height - 8), anchor: .center)
            c.text(ctx, Text("−5").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: well.maxX - w * 5 / 15, y: size.height - 8), anchor: .center)
            c.text(ctx, Text("now").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: well.maxX, y: size.height - 8), anchor: .trailing)

            // Limit line (dB(A) axis).
            if off != nil {
                let ly = c.edge(y(limit - shift)) + c.pixel / 2
                var p = Path()
                p.move(to: CGPoint(x: well.minX, y: ly)); p.addLine(to: CGPoint(x: well.maxX, y: ly))
                ctx.stroke(p, with: .color(RTAStyle.target.opacity(0.85)),
                           style: StrokeStyle(lineWidth: c.pixel, dash: [5, 4]))
                c.text(ctx, Text(String(format: "limit %.0f", limit)).font(RTAStyle.tiny)
                            .foregroundColor(RTAStyle.target),
                       at: CGPoint(x: well.minX + 4, y: ly - 8), anchor: .leading)
            }

            // Traces, newest at the right edge, one point per second.
            let n = LoudnessMonitor.historySeconds
            func x(_ i: Int) -> CGFloat { well.maxX - CGFloat(pts.count - 1 - i) / CGFloat(n - 1) * w }
            func trace(_ value: (LoudnessMonitor.HistoryPoint) -> Double?, _ color: Color) {
                var p = Path()
                var pen = false
                for (i, pt) in pts.enumerated() {
                    guard let v = value(pt), v.isFinite, v > -70 else { pen = false; continue }
                    let point = CGPoint(x: x(i), y: y(v))
                    if pen { p.addLine(to: point) } else { p.move(to: point); pen = true }
                }
                var inner = ctx
                inner.clip(to: Path(well))
                Glow.stroke(inner, p, color: color, width: 1.5)
            }
            if let off {
                trace({ $0.laeq1s.map { $0 + off - shift } }, cyan)
            }
            trace({ $0.shortTerm }, Theme.teal)

            // A reading outside the axis pins to the edge or vanishes, so say it.
            var notes: [(String, Color)] = []
            func offScale(_ onAxis: Double, _ name: String, _ shown: Double, _ color: Color) {
                guard onAxis < bottom || onAxis > top else { return }
                let where_ = onAxis < bottom ? "▼ below" : "▲ above"
                notes.append((LoudFmt.minus(String(format: "%@ the graph: %.1f %@",
                                                   where_, shown, name)), color))
            }
            if let last = pts.last {
                if let off, let a = last.laeq1s, a.isFinite { offScale(a + off - shift, "dB(A)", a + off, cyan) }
                if let s = last.shortTerm, s.isFinite, s > -70 { offScale(s, "LUFS", s, Theme.tealSoft) }
            }
            for (i, note) in notes.enumerated() {
                c.text(ctx, Text(note.0).font(RTAStyle.readout).foregroundColor(note.1),
                       at: CGPoint(x: well.maxX - 8, y: well.maxY - 10 - CGFloat(i) * 15), anchor: .trailing)
            }
            c.frame(ctx, well, color: RTAStyle.plotFrame)
        }
    }
}

// MARK: - Settings

struct LoudnessSettings: View {
    @ObservedObject var monitor: LoudnessMonitor
    @State private var manualOffset = ""

    var body: some View {
        Form {
            Section("Console feed") {
                Stepper("Input: \(monitor.programFirstChannel + 1)\(monitor.programStereo ? "–\(monitor.programFirstChannel + 2)" : "")",
                        value: $monitor.programFirstChannel, in: 0...63)
                Toggle("Stereo pair", isOn: $monitor.programStereo)
                Text(monitor.programStereo
                     ? "Metered as L/R."
                     : "A single input is metered as dual mono, so a mono desk send reads the same as that mix on a stereo pair.")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Target", selection: $monitor.targetLUFS) {
                    ForEach([-14.0, -16, -18, -20, -23, -24], id: \.self) {
                        Text(String(format: "%.0f LUFS", $0)).tag($0)
                    }
                }
                Picker("Scale", selection: $monitor.wideScale) {
                    Text("EBU +9").tag(false)
                    Text("EBU +18").tag(true)
                }
                .pickerStyle(.segmented)
            }
            Section("Mic (sound level)") {
                Toggle("Meter the mic", isOn: $monitor.micEnabled)
                if monitor.micEnabled {
                    Stepper("Input: \(monitor.micChannel + 1)", value: $monitor.micChannel, in: 0...63)
                    if monitor.micChannel == monitor.programFirstChannel
                        || (monitor.programStereo && monitor.micChannel == monitor.programFirstChannel + 1) {
                        Text("The mic is on the same input as the console feed.")
                            .font(.caption).foregroundColor(Theme.warn)
                    }
                }
                Stepper(String(format: "Limit: %.0f dB LAeq,15min", monitor.limitDB),
                        value: $monitor.limitDB, in: 70...115, step: 1)
                Stepper(String(format: "PA set so %.0f LUFS = %.0f dB(A)", monitor.targetLUFS, monitor.paReferenceDB),
                        value: $monitor.paReferenceDB, in: 70...115, step: 1)
                Text("From the propagation test: play a test signal reading the target LUFS here and set the PA to this level at FOH. It lines the two traces up on the history graph.")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Mic calibration") {
                Text(monitor.micOffsetDB.map { String(format: "Offset %.1f dB (dB SPL = dBFS + offset)", $0) }
                     ?? "Not calibrated — mic readings are dBFS.")
                    .font(.caption)
                Picker("Calibrator", selection: $monitor.calibratorDB) {
                    Text("94 dB").tag(94.0)
                    Text("114 dB").tag(114.0)
                }
                .pickerStyle(.segmented)
                Button("Calibrate from calibrator (needs 3 s steady tone)") {
                    monitor.calibrateFromCalibrator()
                }
                .disabled(!monitor.micEnabled || !monitor.running)
                HStack {
                    TextField("Offset by hand (dB)", text: $manualOffset)
                        .frame(width: 140)
                    Button("Set") {
                        if let v = Double(manualOffset.replacingOccurrences(of: ",", with: ".")) {
                            monitor.setManualOffset(v)
                        }
                    }
                    Button("Clear") { monitor.setManualOffset(nil) }
                }
                if let msg = monitor.calibrationMessage {
                    Text(msg).font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("No calibrator? Clear the offset, play steady pink noise, then set offset = the reference meter's dB(A) − this tab's LAeq 1 s.")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .frame(minHeight: 560)
    }
}
