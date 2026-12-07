import AVFoundation
import Foundation
import SwiftUI
import ArtaDSP

/// A frozen spectrum the operator captured to compare against the live trace.
/// Keeps the raw power so it can be re-banded when the banding changes.
struct RTATrace: Identifiable {
    let id = UUID()
    var name: String
    var color: Color
    var shown = true
    let power: [Float]
    let binHz: Double
    let enbw: Float
    var levelsDB: [Float] = []
}

/// Observable live-spectrum state. Its own ObservableObject for the same reason as
/// InputMeter: a ~20 Hz spectrum stream must not invalidate the settings sidebar on
/// every frame.
///
/// The engine hands over the time-averaged *linear* power spectrum; banding, level,
/// peak finding and peak hold all happen here, so changing the banding is instant
/// (no engine restart) and captured traces re-band along with the live one.
final class RTA: ObservableObject {
    static let bandingChoices = [1, 3, 6, 12, 24, 48]
    /// Pastel reference colours, so captures sit softly under the mint live trace.
    static let tracePalette: [Color] = [
        Color(red: 1.00, green: 0.70, blue: 0.42),   // peach
        Color(red: 0.52, green: 0.70, blue: 1.00),   // sky
        Color(red: 0.80, green: 0.62, blue: 1.00),   // lavender
        Color(red: 0.98, green: 0.88, blue: 0.48),   // butter
        Color(red: 0.98, green: 0.60, blue: 0.76),   // pink
        Color(red: 0.92, green: 0.96, blue: 1.00),   // ice (aqua clashed with the teal live trace)
    ]

    @Published private(set) var bands = OctaveBands.make(fraction: 6)
    @Published private(set) var levelsDB: [Float] = []
    @Published private(set) var peakHoldDB: [Float] = []
    @Published private(set) var overallDB: Float = -200
    @Published private(set) var maxDB: Float = -200
    @Published private(set) var peakIndex: Int?
    @Published private(set) var running = false
    @Published private(set) var error: String?
    @Published private(set) var traces: [RTATrace] = []
    @Published private(set) var binHz: Double = 0

    @Published var banding: Int = 6 {
        didSet {
            guard banding != oldValue else { return }
            bands = OctaveBands.make(fraction: banding)
            peakHoldDB = []
            clearHistory()
            traces = traces.map { rebanded($0) }
            recompute()
        }
    }
    @Published var peakHoldEnabled = false {
        didSet { if !peakHoldEnabled { peakHoldDB = [] } }
    }
    /// Freeze the display; the engine keeps running so un-pausing is instant.
    @Published var paused = false

    private let engine = RTAEngine()
    private var lastPower: [Float] = []
    private var enbw: Float = 1.5
    private var captureCount = 0
    /// dB the peak-hold line falls per published frame (20 Hz → 8 dB/s).
    private let peakDecayPerFrame: Float = 0.4

    // MARK: Waterfall history

    /// Rows the waterfall keeps: 48 rows, one every 125 ms, ≈ 6 s of history.
    static let historyRows = 48
    static let historyInterval: CFTimeInterval = 0.125
    /// Recent spectra in the current banding, oldest first. Not @Published: it
    /// only changes alongside `levelsDB`, which already redraws the panel.
    private(set) var history: [[Float]] = []
    /// Bumped on every change, so the waterfall view can skip redraws between rows.
    private(set) var historyVersion = 0
    private var lastHistoryTime: CFAbsoluteTime = 0

    func clearHistory() {
        history = []
        historyVersion &+= 1
    }

    private func pushHistory() {
        guard !levelsDB.isEmpty, levelsDB.count == bands.count else { return }
        history.append(levelsDB)
        if history.count > Self.historyRows { history.removeFirst(history.count - Self.historyRows) }
        historyVersion &+= 1
    }

    func start(inputDeviceID: AudioDeviceID?, channel: Int, fftSize: Int,
               averaging: RTASpectrum.Averaging) {
        engine.stop()
        do {
            try engine.start(inputDeviceID: inputDeviceID, channel: channel, fftSize: fftSize,
                             averaging: averaging) { [weak self] power, binHz, enbw in
                self?.apply(power: power, binHz: binHz, enbw: enbw)
            }
            running = true
            error = nil
        } catch {
            running = false
            self.error = "\(error)"
        }
    }

    func stop() {
        engine.stop()
        running = false
    }

    func resetPeakHold() { peakHoldDB = [] }
    func resetMax() { maxDB = overallDB }

    /// Runs on the main queue (the engine dispatches there).
    /// Feed a spectrum without audio — offscreen design renders only.
    func injectForPreview(power: [Float], binHz: Double, enbw: Float) {
        apply(power: power, binHz: binHz, enbw: enbw, forceHistory: true)
    }

    private func apply(power: [Float], binHz: Double, enbw: Float, forceHistory: Bool = false) {
        guard !paused else { return }
        lastPower = power
        if self.binHz != binHz { self.binHz = binHz }
        self.enbw = enbw
        recompute()
        let now = CFAbsoluteTimeGetCurrent()
        if forceHistory || now - lastHistoryTime >= Self.historyInterval {
            lastHistoryTime = now
            pushHistory()
        }
    }

    private func recompute() {
        guard !lastPower.isEmpty, binHz > 0 else { return }
        let levels = OctaveBands.levelsDB(power: lastPower, binHz: binHz, bands: bands, enbwBins: enbw)
        levelsDB = levels
        overallDB = OctaveBands.totalDB(power: lastPower, binHz: binHz, enbwBins: enbw)
        if overallDB > maxDB { maxDB = overallDB }

        var best: Int? = nil
        for i in levels.indices where best == nil || levels[i] > levels[best!] { best = i }
        peakIndex = best.flatMap { levels[$0] > -150 ? $0 : nil }

        guard peakHoldEnabled else { return }
        if peakHoldDB.count != levels.count {
            peakHoldDB = levels
        } else {
            for i in levels.indices {
                peakHoldDB[i] = levels[i] >= peakHoldDB[i]
                    ? levels[i] : max(levels[i], peakHoldDB[i] - peakDecayPerFrame)
            }
        }
    }

    // MARK: Captured traces

    var canCapture: Bool { !lastPower.isEmpty }

    func capture() {
        guard !lastPower.isEmpty else { return }
        captureCount += 1
        let color = Self.tracePalette[(captureCount - 1) % Self.tracePalette.count]
        traces.append(rebanded(RTATrace(name: "Capture \(captureCount)", color: color,
                                        power: lastPower, binHz: binHz, enbw: enbw)))
    }

    /// Power-average of the shown traces (same FFT only), added as a new trace.
    func averageShown() {
        let shown = traces.filter(\.shown)
        guard let first = shown.first, shown.count > 1,
              shown.allSatisfy({ $0.power.count == first.power.count && $0.binHz == first.binHz })
        else { return }
        var acc = [Float](repeating: 0, count: first.power.count)
        for t in shown { for i in acc.indices { acc[i] += t.power[i] } }
        let n = Float(shown.count)
        captureCount += 1
        traces.append(rebanded(RTATrace(
            name: "Average (\(shown.count))",
            color: Self.tracePalette[(captureCount - 1) % Self.tracePalette.count],
            power: acc.map { $0 / n }, binHz: first.binHz, enbw: first.enbw)))
    }

    var canAverage: Bool {
        let shown = traces.filter(\.shown)
        guard let first = shown.first, shown.count > 1 else { return false }
        return shown.allSatisfy { $0.power.count == first.power.count && $0.binHz == first.binHz }
    }

    func setShown(_ id: UUID, _ on: Bool) {
        guard let i = traces.firstIndex(where: { $0.id == id }) else { return }
        traces[i].shown = on
    }

    func rename(_ id: UUID, _ name: String) {
        guard let i = traces.firstIndex(where: { $0.id == id }) else { return }
        traces[i].name = name
    }

    func cycleColor(_ id: UUID) {
        guard let i = traces.firstIndex(where: { $0.id == id }) else { return }
        let palette = Self.tracePalette
        let next = (palette.firstIndex(of: traces[i].color).map { $0 + 1 } ?? 0) % palette.count
        traces[i].color = palette[next]
    }

    func delete(_ id: UUID) { traces.removeAll { $0.id == id } }
    func deleteAll() { traces.removeAll() }

    private func rebanded(_ t: RTATrace) -> RTATrace {
        var t = t
        t.levelsDB = OctaveBands.levelsDB(power: t.power, binHz: t.binHz, bands: bands, enbwBins: t.enbw)
        return t
    }
}

/// Capture side of the live RTA — sibling to `InputMeterEngine`. Owns the tap and
/// the overlapped framing; all spectrum maths lives in `ArtaDSP.RTASpectrum`.
///
/// It complements the swept measurement rather than replacing it: a sweep yields a
/// precise, gated transfer function of one source, while the RTA shows whatever is
/// in the room live and updates as you move or make changes. No reference channel
/// is involved, so this is a plain spectrum, not a transfer function.
final class RTAEngine {

    private var engine: AVAudioEngine?
    /// All analysis state below is touched only on this queue.
    private let analysisQueue = DispatchQueue(label: "com.highlander.arta.rta", qos: .userInitiated)

    private var spectrum: RTASpectrum?
    private var fftSize = 8192
    private var hop = 2048
    private var pending: [Float] = []
    private var lastPublish: CFAbsoluteTime = 0

    private(set) var isRunning = false

    /// `onPower`: time-averaged linear power spectrum, bin spacing in Hz, and the
    /// window's ENBW in bins — everything needed to band it.
    func start(inputDeviceID: AudioDeviceID?, channel: Int, fftSize: Int,
               averaging: RTASpectrum.Averaging,
               onPower: @escaping ([Float], Double, Float) -> Void) throws {
        stop()
        try ensureMicrophonePermission()

        let engine = AVAudioEngine()
        let format: AVAudioFormat
        if let id = inputDeviceID {
            // Same async device-switch caveat as the meter — wait for the real
            // channel count before installing the tap.
            format = try AudioDevices.ensureInputDeviceSettled(id, on: engine.inputNode, what: "RTA input")
        } else {
            format = engine.inputNode.inputFormat(forBus: 0)
        }
        let channels = Int(format.channelCount)
        guard channels > 0, format.sampleRate > 0 else {
            throw AudioError.message("Selected input device has no input channels.")
        }

        // Cap the hop so the refresh rate stays responsive (~23 Hz at 48 kHz) even
        // at large FFT sizes, where a 50% hop would mean a new frame only every few
        // hundred ms and the display would feel dead.
        let hop = max(min(fftSize / 2, 2048), 1)
        guard let spectrum = RTASpectrum(
            fftSize: fftSize, sampleRate: format.sampleRate,
            hopSeconds: Double(hop) / format.sampleRate,
            smoothing: 0, averaging: averaging)
        else {
            throw AudioError.message("RTA FFT size must be a power of two (got \(fftSize)).")
        }
        let tapChannel = min(max(channel, 0), channels - 1)

        // Prime analysis state before any audio can arrive.
        analysisQueue.sync {
            self.spectrum = spectrum
            self.fftSize = fftSize
            self.hop = hop
            self.pending = []
            self.lastPublish = 0
        }

        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            InputHeartbeat.shared.beat()
            guard let self, let data = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            let ch = min(tapChannel, Int(buffer.format.channelCount) - 1)
            guard ch >= 0 else { return }
            // Copy off the audio thread's buffer, then do all real work on the
            // analysis queue — never run an FFT in the render callback.
            let chunk = Array(UnsafeBufferPointer(start: data[ch], count: frames))
            self.analysisQueue.async { self.ingest(chunk, onPower: onPower) }
        }

        InputHeartbeat.shared.watch(engine)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw AudioError.message("Failed to start RTA engine: \(error.localizedDescription)")
        }

        self.engine = engine
        isRunning = true
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRunning = false
        analysisQueue.async {
            self.pending = []
            self.spectrum?.reset()
        }
    }

    private func ingest(_ chunk: [Float], onPower: @escaping ([Float], Double, Float) -> Void) {
        guard let spectrum else { return }
        pending.append(contentsOf: chunk)
        // If analysis fell behind, throw the backlog away rather than grinding
        // through stale audio — an RTA that lags the room is worse than useless.
        let maxBacklog = fftSize + hop * 4
        if pending.count > maxBacklog { pending.removeFirst(pending.count - maxBacklog) }

        while pending.count >= fftSize {
            let power = spectrum.processPower(frame: Array(pending.prefix(fftSize)))
            pending.removeFirst(hop)
            guard !power.isEmpty else { continue }

            // The hop rate can outrun what's worth drawing; cap UI updates at 20 Hz.
            // The average still integrates every frame — only the display is dropped.
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastPublish >= 1.0 / 20.0 else { continue }
            lastPublish = now
            let binHz = spectrum.sampleRate / Double(spectrum.fftSize)
            let enbw = spectrum.enbwBins
            DispatchQueue.main.async { onPower(power, binHz, enbw) }
        }
    }
}
