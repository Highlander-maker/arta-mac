import SwiftUI
import ArtaDSP

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab: Tab = .frequencyResponse

    enum Tab: String, CaseIterable {
        case frequencyResponse = "Frequency Response"
        case rta = "RTA"
        case loudness = "Loudness"
        case impulse = "Impulse Response"
        case analysis = "Analysis"
        case toneBurst = "Tone Burst"
        case room = "Room Acoustics"
    }

    var body: some View {
        NavigationSplitView {
            SettingsSidebar()
                .scrollContentBackground(.hidden)
                .background(Theme.panel)
                .navigationSplitViewColumnWidth(min: 270, ideal: 290)
        } detail: {
            VStack(spacing: 0) {
                HStack(spacing: 18) {
                    Wordmark()
                    SmartaTabBar(selection: $tab)
                    Spacer(minLength: 8)
                    MeasurementReadouts()
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Theme.panel)

                Rectangle().fill(Theme.hairline).frame(height: 1)

                Group {
                    switch tab {
                    case .frequencyResponse: FRPanel()
                    case .rta: RTAPanel()
                    case .loudness: LoudnessPanel()
                    case .impulse: IRPanel()
                    case .analysis: AnalysisPanel()
                    case .toneBurst: BurstPanel()
                    case .room: RoomPanel()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack(spacing: 8) {
                    if model.isMeasuring || model.isBursting { ProgressView().controlSize(.small) }
                    if model.generatorRunning {
                        Label("GEN", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.hot.opacity(0.85)))
                            .shadow(color: Theme.hot.opacity(0.5), radius: 4)
                    }
                    if let notice = model.inputNotice {
                        Label(notice, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.warn))
                            .fixedSize()
                    }
                    Text(model.statusMessage)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(2)
                        .foregroundColor(Theme.inkDim)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.panel)
            }
            .background(Theme.void)
        }
        .preferredColorScheme(.dark)
        .tint(Theme.teal)
    }
}

/// "smARTA" in the top bar: light type, the "sm" in teal.
struct Wordmark: View {
    var body: some View {
        (Text("sm").foregroundColor(Theme.tealSoft) + Text("ARTA").foregroundColor(Theme.ink))
            .font(.system(size: 15, weight: .light))
            .tracking(0.6)
            .shadow(color: Theme.teal.opacity(0.35), radius: 6)
            .fixedSize()
    }
}

/// Text tabs with a glowing teal underline on the one that's showing.
struct SmartaTabBar: View {
    @Binding var selection: MainView.Tab
    @State private var hovered: MainView.Tab?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MainView.Tab.allCases, id: \.self) { t in
                let on = t == selection
                Button { selection = t } label: {
                    Text(t.rawValue)
                        .font(.system(size: 12, weight: on ? .medium : .regular))
                        .foregroundColor(on ? Theme.tealSoft : (hovered == t ? Theme.ink : Theme.inkDim))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(height: 44)
                        .overlay(alignment: .bottom) {
                            Capsule()
                                .fill(Theme.teal)
                                .frame(height: 2)
                                .padding(.horizontal, 8)
                                .shadow(color: Theme.teal.opacity(0.9), radius: 4)
                                .opacity(on ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? t : (hovered == t ? nil : hovered) }
            }
        }
        .animation(.easeOut(duration: 0.15), value: selection)
    }
}

/// Delay / input peak / correlation chips from the last measurement.
struct MeasurementReadouts: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            if !model.impulseResponse.isEmpty {
                chip("delay", String(format: "%.2f ms",
                                     model.systemDelaySamples / model.irSampleRate * 1000))
            }
            if let peak = model.lastPeakDBFS {
                chip("in pk", String(format: "%.1f dBFS", peak),
                     warn: peak < -60 || peak > -3)
            }
            if let corr = model.lastCorrelationDB {
                chip("corr", String(format: "%.0f dB", corr), warn: corr < -20)
            }
        }
    }

    private func chip(_ title: String, _ value: String, warn: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(Theme.inkDim)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(warn ? Theme.warn : Theme.ink)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Theme.panelRaised))
        .overlay(Capsule().strokeBorder(warn ? Theme.warn.opacity(0.45) : Theme.edge, lineWidth: 1))
    }
}

// MARK: - Input level meter

/// Live gain-staging meter: RMS fill + decaying peak-hold, per input channel.
/// Floor -60 dBFS, ceiling 0 dBFS. Zones: grey below -18, teal -18...-3 (a
/// healthy measurement level lives here), red above -3 (clipping risk).
struct InputMeterView: View {
    @ObservedObject var meter: InputMeter

    private let floorDB: Float = -60
    private let ceilingDB: Float = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = meter.error {
                Text(error)
                    .font(.caption)
                    .foregroundColor(Theme.warn)
            } else if meter.rmsDB.isEmpty {
                Text(meter.running ? "Listening..." : "Meter stopped.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                if !meter.running {
                    // The last levels stay on screen, so say they are old.
                    Text("PAUSED: another view has the input")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Theme.warn)
                }
                ForEach(meter.rmsDB.indices, id: \.self) { ch in
                    channelRow(index: ch)
                }
                .opacity(meter.running ? 1 : 0.3)
            }
        }
    }

    private func channelRow(index: Int) -> some View {
        let rms = meter.rmsDB[index]
        let hold = index < meter.holdDB.count ? meter.holdDB[index] : rms
        return HStack(spacing: 6) {
            Text("In \(index + 1)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .frame(width: 34, alignment: .leading)

            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.panelRaised)
                    Capsule()
                        .fill(zoneColor(rms))
                        .frame(width: fraction(of: rms) * width)
                        .shadow(color: zoneColor(rms).opacity(0.5), radius: 3)
                    // Peak-hold tick
                    Rectangle()
                        .fill(zoneColor(hold).opacity(0.9))
                        .frame(width: 2)
                        .offset(x: max(0, fraction(of: hold) * width - 1))
                }
            }
            .frame(height: 10)

            Text(String(format: "%.0f", hold))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(zoneColor(hold))
                .frame(width: 32, alignment: .trailing)
        }
    }

    private func fraction(of db: Float) -> CGFloat {
        CGFloat(min(max((db - floorDB) / (ceilingDB - floorDB), 0), 1))
    }

    private func zoneColor(_ db: Float) -> Color {
        if db > -3 { return Theme.hot }
        if db > -18 { return Theme.teal }
        return Theme.inkFaint
    }
}

// MARK: - Sidebar

struct SettingsSidebar: View {
    @EnvironmentObject var model: AppModel

    /// Common alignment frequencies: sub/top crossover region + reference tones.
    private let quickFrequencies: [Double] = [40, 63, 80, 100, 125, 1000, 4000, 10_000]

    var body: some View {
        Form {
            Section("Devices") {
                Picker("Output", selection: $model.outputDeviceID) {
                    Text("System default").tag(nil as UInt32?)
                    ForEach(model.devices.filter { $0.outputChannels > 0 }) { dev in
                        Text(dev.label).tag(dev.id as UInt32?)
                    }
                }
                Stepper("Out channel: \(model.outputChannel + 1)", value: $model.outputChannel, in: 0...63)

                Picker("Input", selection: $model.inputDeviceID) {
                    Text("System default").tag(nil as UInt32?)
                    ForEach(model.devices.filter { $0.inputChannels > 0 }) { dev in
                        Text(dev.label).tag(dev.id as UInt32?)
                    }
                }
                .onChange(of: model.inputDeviceID) { _ in model.restartMeterForDeviceChange() }
                if let id = model.inputDeviceID ?? AudioDevices.defaultDeviceID(input: true),
                   AudioDevices.isBuiltIn(id) {
                    Label("Built-in input selected, not a measurement mic. Pick your interface.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(Theme.warn)
                }
                Stepper("In channel: \(model.inputChannel + 1)", value: $model.inputChannel, in: 0...63)

                Toggle("Loop reference (dual-channel)", isOn: $model.useLoopReference)
                if model.useLoopReference {
                    Stepper("Loop channel: \(model.referenceChannel + 1)", value: $model.referenceChannel, in: 0...63)
                    Text("Patch output \(model.referenceChannel + 1) back into input \(model.referenceChannel + 1). The sweep drives the speaker (out \(model.outputChannel + 1)) and the loop together — mic on in \(model.inputChannel + 1) measures the PA, the loop is the reference. Transfer function = mic ÷ loop, SMAART-style.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("Refresh devices") {
                    model.refreshDevices()
                    model.restartMeterForDeviceChange()
                }
            }

            Section("Input levels") {
                InputMeterView(meter: model.meter)
            }

            Section("Sweep") {
                Picker("Preset", selection: $model.sweepPreset) {
                    ForEach(SweepPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .onChange(of: model.sweepPreset) { newValue in
                    model.applyPreset(newValue)
                }
                Text(model.sweepPreset.subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)

                LabeledContent("Range") {
                    HStack(spacing: 4) {
                        TextField("", value: $model.f1, format: .number.grouping(.never))
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: model.f1) { _ in model.sweepFieldEdited() }
                        Text("–").foregroundColor(.secondary)
                        TextField("", value: $model.f2, format: .number.grouping(.never))
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                            .onChange(of: model.f2) { _ in model.sweepFieldEdited() }
                        Text("Hz").foregroundColor(.secondary)
                    }
                }
                Picker("Length", selection: $model.sweepDuration) {
                    Text("0.5 s").tag(0.5)
                    Text("1 s").tag(1.0)
                    Text("2 s").tag(2.0)
                    Text("3 s").tag(3.0)
                    Text("4 s").tag(4.0)
                }
                .onChange(of: model.sweepDuration) { _ in model.sweepFieldEdited() }
                Picker("Level", selection: $model.outputLevelDB) {
                    Text("-6 dBFS").tag(-6.0)
                    Text("-12 dBFS").tag(-12.0)
                    Text("-20 dBFS").tag(-20.0)
                    Text("-30 dBFS").tag(-30.0)
                }
                Picker("Decay wait", selection: $model.postSilence) {
                    Text("0.5 s").tag(0.5)
                    Text("1 s").tag(1.0)
                    Text("1.5 s").tag(1.5)
                    Text("2 s").tag(2.0)
                    Text("4 s").tag(4.0)
                }
                .onChange(of: model.postSilence) { _ in model.sweepFieldEdited() }
            }

            Section {
                Button {
                    model.runMeasurement()
                } label: {
                    Label(model.isMeasuring ? "Measuring..." : "Measure",
                          systemImage: "waveform.badge.mic")
                        .frame(maxWidth: .infinity)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.isMeasuring)
                .controlSize(.large)
            }

            Section("Generator") {
                Picker("Signal", selection: $model.generatorMode) {
                    ForEach(GeneratorMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: model.generatorMode) { _ in model.restartGeneratorIfRunning() }

                if model.generatorMode != .pink {
                    LabeledContent(model.generatorMode == .sine ? "Frequency" : "Centre") {
                        HStack(spacing: 4) {
                            TextField("", value: $model.generatorFrequency, format: .number.grouping(.never))
                                .frame(width: 68)
                                .multilineTextAlignment(.trailing)
                                .onSubmit { model.restartGeneratorIfRunning() }
                            Text("Hz").foregroundColor(.secondary)
                        }
                    }
                    // Quick-pick chips for the usual alignment frequencies.
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4),
                              spacing: 4) {
                        ForEach(quickFrequencies, id: \.self) { f in
                            Button {
                                model.generatorFrequency = f
                                model.restartGeneratorIfRunning()
                            } label: {
                                Text(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(model.generatorFrequency == f ? .accentColor : nil)
                        }
                    }
                }

                if model.generatorMode == .pinkBand {
                    Picker("Bandwidth", selection: $model.generatorFraction) {
                        Text("1/1 octave").tag(1)
                        Text("1/3 octave").tag(3)
                    }
                    .onChange(of: model.generatorFraction) { _ in model.restartGeneratorIfRunning() }
                }

                HStack {
                    Text("Level")
                    Slider(value: $model.generatorLevelDB, in: -50...0, step: 1) { _ in
                        model.generatorLevelChanged()
                    }
                    Text(String(format: "%.0f dB", model.generatorLevelDB))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 46, alignment: .trailing)
                }

                Button {
                    model.toggleGenerator()
                } label: {
                    Label(model.generatorRunning ? "Stop" : "Start",
                          systemImage: model.generatorRunning ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(model.generatorRunning ? Theme.hot : nil)
                .keyboardShortcut("g", modifiers: .command)
                .disabled(model.isMeasuring)
            }

            Section("Alignment Click") {
                Text("Clicks main + subs together — nudge the offset until they land as one hit.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Stepper("Main ch: \(model.clickChannelA + 1)", value: $model.clickChannelA, in: 0...63)
                    .onChange(of: model.clickChannelA) { _ in model.restartAlignmentClickIfRunning() }
                Stepper("Sub ch: \(model.clickChannelB + 1)", value: $model.clickChannelB, in: 0...63)
                    .onChange(of: model.clickChannelB) { _ in model.restartAlignmentClickIfRunning() }

                LabeledContent("Sub offset") {
                    HStack(spacing: 4) {
                        TextField("", value: $model.clickDelayMsB, format: .number.precision(.fractionLength(1)))
                            .frame(width: 56)
                            .multilineTextAlignment(.trailing)
                            .onSubmit { model.restartAlignmentClickIfRunning() }
                        Text("ms").foregroundColor(.secondary)
                    }
                }
                Slider(value: $model.clickDelayMsB, in: -50...50, step: 0.1) { _ in
                    model.restartAlignmentClickIfRunning()
                }
                HStack(spacing: 4) {
                    ForEach([-5.0, -1.0, -0.5, 0.5, 1.0, 5.0], id: \.self) { nudge in
                        Button(nudge > 0 ? "+\(nudge, specifier: "%.1f")" : "\(nudge, specifier: "%.1f")") {
                            model.clickDelayMsB += nudge
                            model.restartAlignmentClickIfRunning()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Spacer()
                    Button("Zero") {
                        model.clickDelayMsB = 0
                        model.restartAlignmentClickIfRunning()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                HStack {
                    Text("Rate")
                    Slider(value: $model.clickRateHz, in: 0.5...8, step: 0.5) { _ in
                        model.restartAlignmentClickIfRunning()
                    }
                    Text(String(format: "%.1f Hz", model.clickRateHz))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 46, alignment: .trailing)
                }

                HStack {
                    Text("Level")
                    Slider(value: $model.clickLevelDB, in: -50...0, step: 1) { _ in
                        model.clickLevelChanged()
                    }
                    Text(String(format: "%.0f dB", model.clickLevelDB))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 46, alignment: .trailing)
                }

                Button {
                    model.toggleAlignmentClick()
                } label: {
                    Label(model.clickRunning ? "Stop" : "Start",
                          systemImage: model.clickRunning ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(model.clickRunning ? Theme.hot : nil)
                .disabled(model.isMeasuring)
            }

            Section("Files") {
                Button("Load .pir...") { model.loadPIR() }
                Button("Save .pir...") { model.savePIR() }
                    .disabled(model.impulseResponse.isEmpty)
                Button("Export .frd...") { model.exportFRD() }
                    .disabled(model.currentFR == nil)
                Button("Load burst...") { model.loadBurst() }
                Button("Save burst...") { model.saveBurst() }
                    .disabled(model.burstResult == nil)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Frequency response panel

struct FRPanel: View {
    @EnvironmentObject var model: AppModel
    /// Observed so zoom/pan redraws this panel — and only this panel.
    @EnvironmentObject var viewport: PlotViewport

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                if model.trialDelayAvailable {
                    HairlineH()
                    trialDelayRow
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                }
                if !model.overlays.isEmpty {
                    HairlineH()
                    OverlayStrip(overlays: model.overlays) { model.renameOverlay($0, to: $1) }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                HairlineH()
                FRPlotHost(
                    trial: model.trial,
                    overlays: model.overlays,
                    showPhase: model.showPhase,
                    unwrapPhase: model.phaseUnwrap,
                    fLow: model.frLow,
                    fHigh: model.frHigh,
                    onZoomToRange: { model.frZoom(to: $0, $1) },
                    onResetZoom: { model.frResetZoom() }
                )
                .environment(\.smartaFramed, false)
            }
            HairlineV()
            rail
        }
        .environment(\.colorScheme, .dark)
        .smartaPanel(radius: 12, fill: RTAStyle.chrome)
        .padding(8)
    }

    /// Smoothing, gate, FFT and phase, as pills (same as the RTA's top bar).
    private var topBar: some View {
        HStack(spacing: 8) {
            PillMenu(title: "Smoothing", value: smoothingName, selection: $model.smoothing) {
                Text("None").tag(0)
                Text("1/1").tag(1)
                Text("1/3").tag(3)
                Text("1/6").tag(6)
                Text("1/12").tag(12)
                Text("1/24").tag(24)
            }
            .onChange(of: model.smoothing) { _ in model.recomputeFrequencyResponse() }

            PillMenu(title: "Gate", value: gateName, selection: $model.gateTailFraction) {
                Text("Uniform").tag(0.0)
                Text("Hann 12%").tag(0.12)
                Text("Hann 25%").tag(0.25)
                Text("Hann 50%").tag(0.5)
            }
            .onChange(of: model.gateTailFraction) { _ in model.recomputeFrequencyResponse() }

            PillMenu(title: "FFT", value: "\(model.fftSize)", selection: $model.fftSize) {
                Text("4096").tag(4096)
                Text("8192").tag(8192)
                Text("16384").tag(16384)
                Text("32768").tag(32768)
                Text("65536").tag(65536)
                Text("131072").tag(131072)
            }
            .onChange(of: model.fftSize) { _ in model.recomputeFrequencyResponse() }

            PillToggle(title: "Phase", isOn: $model.showPhase)
            PillToggle(title: "Unwrap", isOn: $model.phaseUnwrap, enabled: model.showPhase)
                .help("Draw phase as one continuous line instead of wrapping at ±180°. Unwraps across the visible span, so zooming into the crossover also tidies it up.")

            // Only shown while zoomed — it doubles as the readout of what
            // band you're looking at, and as the discoverable way back out
            // for anyone who hasn't found Esc.
            if model.frIsZoomed {
                PillButton(title: zoomLabel, icon: "arrow.left.and.right") { _ = model.frResetZoom() }
                    .help("Showing \(zoomLabel). Click (or press Esc) for full range. Right-drag the plot to zoom.")
            }

            Spacer(minLength: 8)

            Text(fftInfo)
                .font(RTAStyle.tiny)
                .foregroundColor(model.effectiveFFTSize != model.fftSize ? Theme.warn : RTAStyle.dim)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
    }

    /// Store, target and clear: the main actions, down the right like the RTA's.
    private var rail: some View {
        IconRail {
            RailButton(icon: "square.stack.3d.up", label: "Overlay", active: false,
                       enabled: model.currentFR != nil) { model.setCurrentAsOverlay() }
                .help("Keep the current curve as an overlay. The first one is white: your reference to line up against.")
            RailButton(icon: "scope", label: "Target", active: false) { model.loadTargetCurve() }
                .help("Load a target curve (drawn amber, dashed)")
            Spacer()
            RailButton(icon: "trash", label: "Clear", active: false,
                       enabled: !model.overlays.isEmpty) { model.clearOverlays() }
                .help("Remove all overlays")
        }
    }

    private var smoothingName: String {
        model.smoothing == 0 ? "None" : "1/\(model.smoothing)"
    }

    private var gateName: String {
        model.gateTailFraction == 0 ? "Uniform" : String(format: "Hann %.0f%%", model.gateTailFraction * 100)
    }

    private var fftInfo: String {
        if model.effectiveFFTSize != model.fftSize {
            return "using \(model.effectiveFFTSize) (gate longer)"
        }
        guard model.irSampleRate > 0 else { return "" }
        return String(format: "%.2f Hz/bin", model.irSampleRate / Double(model.effectiveFFTSize))
    }

    /// Trial delay: slide it and the live curve's phase rotates against the frozen
    /// overlay's. Magnitude can't move — a delay doesn't change it — so the
    /// Combined trace is what shows whether the sum actually improved.
    @ViewBuilder
    private var trialDelayRow: some View {
        HStack(spacing: 10) {
            TrialDelayControls(trial: model.trial)

            HairlineV().frame(height: 16)

            PillToggle(title: "Sum", icon: "plus.forwardslash.minus", isOn: $model.showCombined,
                       enabled: model.combinePartner != nil)
                .help("Draw the vector sum of the overlay and the live curve after delay, gain and flip, in both phase and magnitude (purple)")

            if model.showCombined, model.combinableOverlays.count > 1 {
                PillMenu(title: "with", value: model.combinePartner?.name ?? "—",
                         selection: $model.combineWithID) {
                    ForEach(model.combinableOverlays) { overlay in
                        Text(overlay.name).tag(overlay.id as UUID?)
                    }
                }
            }

            if model.showCombined, let reason = model.combineBlockedReason {
                Text(reason)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.warn)
                    .lineLimit(2)
            }

            Spacer()
        }
    }

    private var zoomLabel: String {
        func fmt(_ f: Double) -> String {
            f >= 1000 ? String(format: "%.1fk", f / 1000) : String(format: "%.0f", f)
        }
        return "\(fmt(model.frLow))–\(fmt(model.frHigh)) Hz"
    }
}

/// The stored overlays as chips: colour, name and arrival time. Double-click a
/// name (or press the pencil) to rename; Return keeps it, Esc cancels.
struct OverlayStrip: View {
    @Environment(\.rtaOffscreen) private var offscreen
    let overlays: [FRCurve]
    let onRename: (UUID, String) -> Void
    @State private var editing: UUID?
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        if offscreen {
            row
        } else {
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            Text("OVERLAYS").font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            ForEach(overlays) { chip($0) }
            Spacer(minLength: 0)
        }
        .frame(height: 24)
    }

    private func chip(_ curve: FRCurve) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(curve.color).frame(width: 14, height: 3)
            if editing == curve.id {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(RTAStyle.small)
                    .frame(width: 140)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = nil }
                    .onChange(of: focused) { isFocused in if !isFocused { commit() } }
            } else {
                Text(curve.name)
                    .font(RTAStyle.small)
                    .foregroundColor(RTAStyle.text)
                    .lineLimit(1)
                    .onTapGesture(count: 2) { begin(curve) }
            }
            if let delay = curve.arrivalLabel {
                Text(delay).font(RTAStyle.tiny).foregroundColor(RTAStyle.dim)
            }
            Button { begin(curve) } label: { Image(systemName: "pencil").font(.system(size: 9)) }
                .buttonStyle(.plain)
                .foregroundColor(RTAStyle.dim)
        }
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Capsule().fill(RTAStyle.plotBG))
        .help(curve.arrivalLabel == nil
              ? "Double-click the name to rename."
              : "Time is this measurement's arrival, interface latency included. Double-click the name to rename.")
    }

    private func begin(_ curve: FRCurve) {
        draft = curve.name
        editing = curve.id
        // The field doesn't exist until this render pass is over.
        DispatchQueue.main.async { focused = true }
    }

    private func commit() {
        guard let id = editing else { return }
        editing = nil
        onRename(id, draft)
    }
}

/// The FR plot, observing the trial-delay model directly: a slider drag
/// redraws this and nothing else. Overlays are the plot's static layer (they
/// don't move while you drag); the delayed live curve and the predicted sum
/// are the moving layer.
struct FRPlotHost: View {
    @ObservedObject var trial: TrialDelayModel
    let overlays: [FRCurve]
    let showPhase: Bool
    let unwrapPhase: Bool
    let fLow: Double
    let fHigh: Double
    let onZoomToRange: (Double, Double) -> Void
    let onResetZoom: () -> Bool
    /// Magnitude window: scroll moves it, shift-scroll zooms, double-click fits.
    @State private var dbTop: Double = 20
    @State private var dbRange: Double = 80
    @State private var fitted = false

    var body: some View {
        var moving: [FRCurve] = []
        // The trimmed version of the live curve, so its phase follows the
        // controls. Identical to `currentFR` with no delay, gain or flip.
        if let current = trial.display { moving.append(current) }
        if let combined = trial.combined { moving.append(combined) }
        return FRPlotView(
            staticCurves: trial.overlays, movingCurves: moving,
            showPhase: showPhase, unwrapPhase: unwrapPhase,
            fLow: fLow, fHigh: fHigh, dbTop: dbTop, dbRange: dbRange,
            onZoomToRange: onZoomToRange, onResetZoom: onResetZoom,
            onScrollDB: { dy, precise, shift in
                if shift {
                    dbRange = min(max(dbRange * exp(-Double(dy) * (precise ? 0.01 : 0.08)), 12), 150)
                } else {
                    dbTop = min(max(dbTop + Double(dy) * (precise ? 0.25 : 3), -150), 60)
                }
            },
            onFitDB: { fit(moving) },
            phaseCaption: trial.referenceName.map { "PHASE  ·  ref: \($0) arrival" } ?? "PHASE")
            .onAppear { if !fitted, fit(moving) { fitted = true } }
            .onChange(of: trial.display?.id) { _ in
                if !fitted, fit(overlays + [trial.display].compactMap { $0 }) { fitted = true }
            }
    }

    /// A ±18 dB window (36 dB, 3 dB grid — Open Sound Meter's view) centred
    /// on the curves' median level between 100 Hz and 10 kHz.
    @discardableResult
    private func fit(_ moving: [FRCurve]) -> Bool {
        var levels: [Float] = []
        for c in overlays + moving where !c.isTarget {
            for (i, f) in c.frequencies.enumerated() where f >= 100 && f <= 10_000 && i < c.magnitudesDB.count {
                if i % 8 == 0, c.magnitudesDB[i] > -150 { levels.append(c.magnitudesDB[i]) }
            }
        }
        guard !levels.isEmpty else { return false }
        levels.sort()
        let mid = Double(levels[levels.count / 2])
        dbRange = 36
        dbTop = ((mid + 18) / 3).rounded() * 3
        return true
    }
}

/// Slider, readout and nudges for the trial delay — its own view, observing
/// only the trial-delay model, so dragging doesn't re-run the whole panel.
struct TrialDelayControls: View {
    @Environment(\.rtaOffscreen) private var offscreen
    @ObservedObject var trial: TrialDelayModel

    var body: some View {
        HStack(spacing: 8) {
            BarLabel("Trial delay")

            Group {
                if offscreen {
                    // Drawn stand-in: ImageRenderer can't draw AppKit sliders.
                    Capsule().fill(Theme.teal).frame(height: 3)
                        .overlay(alignment: .center) { Circle().fill(Theme.ink).frame(width: 12, height: 12) }
                } else {
                    Slider(value: $trial.delayMs, in: -50...50).controlSize(.small)
                }
            }
            .frame(minWidth: 140)

            Text(String(format: "%+.2f ms · %+.2f m", trial.delayMs,
                        Acoustics.distanceMeters(forDeltaMs: trial.delayMs))
                    .replacingOccurrences(of: "-", with: "−"))
                .font(RTAStyle.readout)
                .foregroundColor(trial.delayMs == 0 ? RTAStyle.text : Theme.tealSoft)
                .frame(width: 148, alignment: .leading)

            PillButton(title: "", icon: "minus") { nudge(-0.05) }
                .help("Nudge 0.05 ms earlier")
            PillButton(title: "", icon: "plus") { nudge(0.05) }
                .help("Nudge 0.05 ms later")
            PillButton(title: "Zero", enabled: trial.delayMs != 0) { trial.delayMs = 0 }

            HairlineV().frame(height: 16)

            BarLabel("Gain")
            PillButton(title: "", icon: "minus") {
                trial.gainDB = max(((trial.gainDB - 0.5) * 2).rounded() / 2, -24)
            }
            .help("Live curve 0.5 dB down")
            Text(String(format: "%+.1f dB", trial.gainDB).replacingOccurrences(of: "-", with: "−"))
                .font(RTAStyle.readout)
                .foregroundColor(trial.gainDB == 0 ? RTAStyle.text : Theme.tealSoft)
                .frame(width: 54)
                .onTapGesture(count: 2) { trial.gainDB = 0 }
                .help("Double-click for 0 dB")
            PillButton(title: "", icon: "plus") {
                trial.gainDB = min(((trial.gainDB + 0.5) * 2).rounded() / 2, 24)
            }
            .help("Live curve 0.5 dB up")
            PillToggle(title: "Flip", icon: "arrow.up.arrow.down", isOn: $trial.inverted)
                .help("Flip the live curve's polarity before summing")
        }
    }

    private func nudge(_ ms: Double) {
        trial.delayMs = min(max(((trial.delayMs + ms) * 100).rounded() / 100, -100), 100)
    }
}

// MARK: - Impulse response panel

struct IRPanel: View {
    @EnvironmentObject var model: AppModel
    /// Observed so zoom/pan redraws this panel — and only this panel.
    @EnvironmentObject var viewport: PlotViewport

    private var empty: Bool { model.impulseResponse.isEmpty }
    private var zoomed: Bool { model.irViewLength > 0 && !empty }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                HairlineH()
                IRPlotView(
                    samples: model.impulseResponse,
                    sampleRate: model.irSampleRate,
                    visibleStart: model.irVisibleRange.lowerBound,
                    visibleLength: max(model.irVisibleRange.count, 1),
                    ampZoom: model.irAmpZoom,
                    signalPeak: model.irPeak,
                    frozenSamples: model.frozenIR,
                    frozenPeak: model.frozenIRPeak,
                    frozenPeakIndex: model.frozenIRPeakIndex,
                    currentPeakIndex: model.irPeakIndex,
                    deltaMs: model.irDeltaMs,
                    cursorSample: $model.cursorSample,
                    markerSample: $model.markerSample,
                    onGateChanged: { model.recomputeFrequencyResponse() },
                    onZoom: { factor, pivot in model.irZoom(factor: factor, center: pivot) },
                    onAmpZoom: { factor in model.irAmpZoomBy(factor) },
                    onPan: { delta in model.irPanBy(delta) }
                )
                .environment(\.smartaFramed, false)

                if zoomed {
                    HairlineH()
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 10))
                            .foregroundColor(RTAStyle.dim)
                        Slider(
                            value: Binding(
                                get: { Double(model.irVisibleRange.lowerBound) },
                                set: { model.irViewStart = Int($0) }
                            ),
                            in: 0...Double(max(model.impulseResponse.count - model.irVisibleRange.count, 1))
                        )
                        .controlSize(.small)
                        Text(String(format: "%.0f–%.0f ms",
                                    Double(model.irVisibleRange.lowerBound) / model.irSampleRate * 1000,
                                    Double(model.irVisibleRange.upperBound) / model.irSampleRate * 1000))
                            .font(RTAStyle.tiny)
                            .foregroundColor(RTAStyle.dim)
                            .frame(width: 96, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                }
            }
            HairlineV()
            rail
        }
        .environment(\.colorScheme, .dark)
        .smartaPanel(radius: 12, fill: RTAStyle.chrome)
        .padding(8)
    }

    /// How to drive the plot on the left, the delay readout on the right.
    private var topBar: some View {
        HStack(spacing: 8) {
            Text("Scroll: zoom · Shift-scroll: amplitude · Click: gate start · Shift-click: gate end")
                .font(RTAStyle.tiny)
                .foregroundColor(RTAStyle.dim)
                .lineLimit(1)
            Spacer(minLength: 8)
            if !model.frozenIR.isEmpty, let d = model.irDeltaMs {
                HStack(spacing: 6) {
                    Text("Δ").foregroundColor(RTAStyle.dim)
                    Text(String(format: "%.2f ms · %.2f m", d, Acoustics.distanceMeters(forDeltaMs: abs(d)))
                            .replacingOccurrences(of: "-", with: "−"))
                        .font(RTAStyle.readout)
                        .foregroundColor(Theme.tealSoft)
                }
                .font(RTAStyle.small)
                .modifier(Pill(active: true))
                .help("Arrival difference against the frozen reference (white)")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
    }

    /// Zoom, fit, gate and peak, then freeze / clear the reference.
    private var rail: some View {
        IconRail {
            RailButton(icon: "plus.magnifyingglass", label: "Zoom in", active: false,
                       enabled: !empty, shortcut: "=") { model.irZoom(factor: 0.5) }
                .help("Zoom in (around the cursor)  =")
            RailButton(icon: "minus.magnifyingglass", label: "Zoom out", active: false,
                       enabled: !empty, shortcut: "-") { model.irZoom(factor: 2.0) }
                .help("Zoom out  −")
            RailButton(icon: "arrow.up.left.and.arrow.down.right", label: "Fit", active: false,
                       enabled: !empty && (zoomed || model.irAmpZoom > 1.01), shortcut: "0") { model.irFit() }
                .help("Show the whole impulse response  0")
            RailButton(icon: "rectangle.dashed", label: "Gate", active: false,
                       enabled: !empty && model.markerSample != nil) { model.irZoomToGate() }
                .help("Zoom to fit the current gate")
            RailButton(icon: "arrow.right.to.line", label: "Peak", active: false, enabled: !empty) {
                model.cursorSample = max(0, model.peakIndex(of: model.impulseResponse) - 20)
                model.recomputeFrequencyResponse()
            }
            .help("Move the cursor to just before the peak")
            Rectangle().fill(RTAStyle.hairline).frame(height: 1).padding(.vertical, 6).padding(.horizontal, 12)
            if model.frozenIR.isEmpty {
                RailButton(icon: "snowflake", label: "Freeze", active: false, enabled: !empty) { model.freezeIR() }
                    .help("Snapshot this IR as a delay reference, then move the mic and measure again")
            } else {
                RailButton(icon: "snowflake", label: "Clear ref", active: true) { model.clearFrozenIR() }
                    .help("Remove the frozen reference IR")
            }
            Spacer()
        }
    }
}

// MARK: - Room acoustics panel

struct RoomPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Recompute") { model.recomputeRoomAcoustics() }
                    .disabled(model.impulseResponse.isEmpty)
                Button("Compute STI") { model.computeSTI() }
                    .disabled(model.impulseResponse.isEmpty)
                Spacer()
                if let sti = model.stiResult {
                    Text(String(format: "STI %.2f (%@) · %%ALcons %.1f%%",
                                sti.sti, sti.rating, sti.alcons))
                        .font(.system(size: 12, design: .monospaced))
                        .bold()
                }
            }
            .padding([.top, .leading, .trailing], 8)

            if model.bandParams.isEmpty && model.roomParams == nil {
                Spacer()
                Text("Run a measurement (or load a .pir) to see ISO 3382 room parameters.")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                paramTable
                Spacer()
            }
        }
    }

    private var paramTable: some View {
        let columns = [("", 70.0)] + model.bandParams.map { (format(center: $0.center), 70.0) } + [("Wide", 70.0)]
        let rows: [(String, (RoomAcousticParams) -> String)] = [
            ("T30 (s)", { $0.t30.map { String(format: "%.2f", $0) } ?? "–" }),
            ("T20 (s)", { $0.t20.map { String(format: "%.2f", $0) } ?? "–" }),
            ("EDT (s)", { $0.edt.map { String(format: "%.2f", $0) } ?? "–" }),
            ("C50 (dB)", { String(format: "%.1f", $0.c50) }),
            ("C80 (dB)", { String(format: "%.1f", $0.c80) }),
            ("D50 (%)", { String(format: "%.0f", $0.d50) }),
            ("Ts (ms)", { String(format: "%.0f", $0.ts) }),
        ]

        return ScrollView(.horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    ForEach(columns.indices, id: \.self) { i in
                        Text(columns[i].0).bold().frame(minWidth: 60, alignment: .trailing)
                    }
                }
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        Text(rows[r].0).bold().frame(minWidth: 60, alignment: .trailing)
                        ForEach(model.bandParams.indices, id: \.self) { b in
                            Text(rows[r].1(model.bandParams[b].params))
                                .font(.system(size: 11, design: .monospaced))
                        }
                        if let wide = model.roomParams {
                            Text(rows[r].1(wide))
                                .font(.system(size: 11, design: .monospaced))
                        } else {
                            Text("–")
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func format(center: Double) -> String {
        center >= 1000 ? "\(Int(center / 1000))k" : "\(Int(center))"
    }
}
