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
                    .frame(width: 210)
                hairlineV
                ProgramReadouts(monitor: monitor)
                    .frame(maxWidth: .infinity)
                hairlineV
                MicReadouts(monitor: monitor)
                    .frame(width: 330)
            }
            .frame(height: 330)
            hairlineH
            LoudnessHistory(monitor: monitor)
                .frame(minHeight: 160, maxHeight: .infinity)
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

/// M and S bars on the EBU scale: +9 runs target−18 … target+9 LU, +18 runs
/// target−36 … target+18 (EBU Tech 3341). Green to target, amber above, red
/// past +3 LU. The integrated value is the white tick between them. While
/// metering, the bars glide at the display's frame rate between the 10 Hz
/// readings; the numbers beside them are the real values.
struct LoudnessBars: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var monitor: LoudnessMonitor
    @State private var glide = Glide(rise: 0.03, fall: 0.09)

    var body: some View {
        let s = monitor.snapshot
        // -200 = no reading, which Glide jumps to rather than eases.
        let values: [Float] = [s?.momentary, s?.shortTerm].map { v in v.map { Float($0) } ?? -200 }
        Group {
            if monitor.running && !offscreen {
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        let g = glide.step(toward: values, at: tl.date)
                        draw(ctx, size, momentary: Double(g[0]), shortTerm: Double(g[1]), integrated: s?.integrated)
                    }
                }
            } else {
                Canvas { ctx, size in
                    draw(ctx, size, momentary: Double(values[0]), shortTerm: Double(values[1]),
                         integrated: s?.integrated)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, momentary: Double, shortTerm: Double,
                      integrated: Double?) {
        let c = Crisp(scale: scale)
        let top = monitor.wideScale ? 18.0 : 9.0
        let bottom = monitor.wideScale ? -36.0 : -18.0
        let step = monitor.wideScale ? 6.0 : 3.0
        let target = monitor.targetLUFS
        let labelW: CGFloat = 34, barW: CGFloat = 46, gap: CGFloat = 18
        let topPad: CGFloat = 26, botPad: CGFloat = 14
        let h = size.height - topPad - botPad
        func y(_ lu: Double) -> CGFloat {
            let cl = min(max(lu, bottom), top)
            return topPad + CGFloat((top - cl) / (top - bottom)) * h
        }
        let x0 = labelW + 12, x1 = x0 + barW + gap

        // Bar wells first, so the grid ticks run across them.
        for x in [x0, x1] {
            ctx.fill(Path(c.rect(CGRect(x: x, y: topPad, width: barW, height: h))), with: .color(RTAStyle.plotBG))
        }

        // Scale labels (LU relative to target).
        var lu = top
        while lu >= bottom - 0.001 {
            let yy = y(lu)
            c.text(ctx, Text(lu == 0 ? "0" : LoudFmt.minus(String(format: "%+.0f", lu)))
                        .font(RTAStyle.tiny).foregroundColor(lu == 0 ? RTAStyle.text : RTAStyle.dim),
                   at: CGPoint(x: labelW, y: yy), anchor: .trailing)
            c.hLine(ctx, y: yy, from: x0 - 4, to: x1 + barW + 4, color: RTAStyle.grid)
            lu -= step
        }

        func bar(_ x: CGFloat, _ v: Double, _ label: String) {
            c.text(ctx, Text(label).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim),
                   at: CGPoint(x: x + barW / 2, y: topPad - 14))
            guard v > -70 else { return }
            let rel = v - target
            // Three colour zones, clipped to the current level, edges on whole pixels.
            let zones: [(Double, Double, Color)] = [
                (bottom, 0, RTAStyle.green),
                (0, 3, RTAStyle.accent),
                (3, top, RTAStyle.target),
            ]
            for (lo, hi, color) in zones where rel > lo {
                let yt = c.edge(y(min(rel, hi))), yb = c.edge(y(lo))
                let r = CGRect(x: c.edge(x), y: yt, width: c.edge(x + barW) - c.edge(x),
                               height: max(0, yb - yt))
                // Same lit-bar look as the RTA meter: bright at the top, soft glow.
                ctx.fill(Path(r.insetBy(dx: -4, dy: 0)), with: .color(color.opacity(0.08)))
                ctx.fill(Path(r), with: .linearGradient(
                    Gradient(colors: [color, color.opacity(0.55)]),
                    startPoint: CGPoint(x: r.midX, y: yt), endPoint: CGPoint(x: r.midX, y: y(bottom))))
            }
        }
        bar(x0, momentary, "M")
        bar(x1, shortTerm, "S")

        // Target line.
        c.hLine(ctx, y: y(0), from: x0 - 6, to: x1 + barW + 6, color: .white.opacity(0.9), pixels: 2 * c.scale)

        // Integrated tick in the gap.
        if let i = integrated {
            let iy = c.edge(y(i - target))
            var p = Path()
            p.move(to: CGPoint(x: x0 + barW + 2, y: iy - 5))
            p.addLine(to: CGPoint(x: x0 + barW + gap / 2 + 3, y: iy))
            p.addLine(to: CGPoint(x: x0 + barW + 2, y: iy + 5))
            p.closeSubpath()
            ctx.fill(p, with: .color(RTAStyle.text))
            c.text(ctx, Text("I").font(RTAStyle.tiny).foregroundColor(RTAStyle.text),
                   at: CGPoint(x: x0 + barW + gap / 2, y: iy - 11))
        }
    }
}

// MARK: - Program readouts

struct ProgramReadouts: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var monitor: LoudnessMonitor

    var body: some View {
        let s = monitor.snapshot
        let t = monitor.targetLUFS
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("CONSOLE FEED — EBU R 128").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
                Spacer()
                if monitor.programClipHeld {
                    loudWarning("FEED CLIPPING — lower the interface gain")
                } else if monitor.feedSilent {
                    loudWarning("FEED SILENT — check In \(monitor.programFirstChannel + 1)")
                }
            }
            HStack(spacing: 10) {
                big("MOMENTARY", "400 ms", s?.momentary, target: t)
                big("SHORT-TERM", "3 s", s?.shortTerm, target: t)
                big("INTEGRATED", s.map { LoudFmt.duration($0.integratedSeconds) } ?? "—",
                    s?.integrated, target: t, emphasised: true)
            }
            HStack(spacing: 18) {
                stat("LRA", s?.range.map { String(format: "%.1f LU", $0) } ?? "—")
                stat("MAX M", s.map { LoudFmt.lufs($0.maxMomentary.isFinite ? $0.maxMomentary : nil) } ?? "—")
                stat("MAX S", s.map { LoudFmt.lufs($0.maxShortTerm.isFinite ? $0.maxShortTerm : nil) } ?? "—")
                stat("TRUE PEAK", truePeakText(s?.truePeakMax ?? []),
                     color: (s?.truePeakMax.max() ?? -100) > -1 ? RTAStyle.target : RTAStyle.text)
                stat("TO TARGET", s?.integrated.map { LoudFmt.signed(t - $0) + " dB" } ?? "—")
            }
            HStack(spacing: 10) {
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
                if !monitor.isIntegrating {
                    Text("PAUSED — integrated, LRA and maxima are frozen")
                        .font(RTAStyle.tiny).foregroundColor(RTAStyle.accent)
                }
                if monitor.hasGap {
                    Text("Integrated has gaps: metering stopped (tab change, sweep or input restart)")
                        .font(RTAStyle.tiny).foregroundColor(RTAStyle.accent)
                        .lineLimit(2)
                }
                Spacer()
            }
            .controlSize(.small)
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func truePeakText(_ tp: [Double]) -> String {
        guard !tp.isEmpty else { return "—" }
        return tp.map { $0.isFinite ? LoudFmt.minus(String(format: "%.1f", $0)) : "−inf" }
            .joined(separator: " / ") + " dBTP"
    }

    private func big(_ title: String, _ sub: String, _ value: Double?, target: Double,
                     emphasised: Bool = false) -> some View {
        let rel = value.flatMap { $0 > -70 ? $0 - target : nil }
        let relColor: Color = rel.map { $0 > 3 ? RTAStyle.target : $0 > 0 ? RTAStyle.accent : RTAStyle.greenText }
            ?? RTAStyle.dim
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
                Spacer()
                Text(sub).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(LoudFmt.lufs(value))
                    .font(Theme.display(emphasised ? 44 : 38))
                    .foregroundColor(emphasised ? Theme.tealSoft : RTAStyle.text)
                Text("LUFS").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            }
            Text(rel.map { LoudFmt.signed($0) + " LU" } ?? " ")
                .font(RTAStyle.readout).foregroundColor(relColor)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(emphasised ? Theme.teal.opacity(0.07) : RTAStyle.plotBG))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(emphasised ? Theme.teal.opacity(0.35) : Theme.edge, lineWidth: 1))
    }

    private func stat(_ label: String, _ value: String, color: Color = RTAStyle.text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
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
