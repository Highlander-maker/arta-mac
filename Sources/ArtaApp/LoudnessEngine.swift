import AVFoundation
import Foundation
import ArtaDSP

/// Which device inputs feed the loudness tab.
struct LoudnessConfig: Equatable {
    /// Console feed: one channel (metered as dual mono) or a stereo pair. 0-based.
    var programChannels: [Int]
    /// Measurement mic for the dB(A) side; nil = no SPL metering.
    var micChannel: Int?

    /// Dual mono for a single feed, so a mono desk send reads the same as the
    /// same mix on both legs of a stereo pair.
    var channelWeights: [Double] { programChannels.count == 1 ? [2] : [1, 1] }
}

/// Everything the loudness tab draws, published at 10 Hz.
struct LoudnessSnapshot {
    var momentary: Double?
    var shortTerm: Double?
    var integrated: Double?
    var range: Double?
    var maxMomentary: Double
    var maxShortTerm: Double
    var integratedSeconds: Double
    var truePeakMax: [Double]
    var truePeakRecent: [Double]
    /// Highest recent sample peak across the program channels, dBFS.
    var programPeakDBFS: Double
    var mic: SoundLevelMeter.Reading?
    var sampleRate: Double
    var isIntegrating: Bool
}

/// Capture side of the loudness tab, sibling to `RTAEngine`. One tap feeds an
/// R 128 meter (console channels) and a sound level meter (mic channel).
///
/// The meters outlive a stop/start as long as the device rate and channel
/// choice don't change, so leaving the tab or running a sweep pauses the
/// show's integrated reading instead of wiping it.
final class LoudnessEngine {

    private var engine: AVAudioEngine?
    private let analysisQueue = DispatchQueue(label: "com.highlander.arta.loudness", qos: .userInitiated)

    // Touched only on analysisQueue.
    private var loudness: LoudnessMeter?
    private var level: SoundLevelMeter?
    private var config: LoudnessConfig?
    private var lastPublish: CFAbsoluteTime = 0
    /// Highest sample peak and true peak since the last snapshot: the screen
    /// updates at 10 Hz but audio arrives faster, and a bar must not miss one.
    private var peakSincePublish: Float = 0
    private var truePeakSincePublish: [Double] = []

    private(set) var isRunning = false

    /// Returns true when the meters were rebuilt (new rate or channels), i.e.
    /// any previous integrated reading is gone.
    @discardableResult
    func start(inputDeviceID: AudioDeviceID?, config: LoudnessConfig,
               onSnapshot: @escaping (LoudnessSnapshot) -> Void) throws -> Bool {
        stop()
        try ensureMicrophonePermission()

        let engine = AVAudioEngine()
        let format: AVAudioFormat
        if let id = inputDeviceID {
            format = try AudioDevices.ensureInputDeviceSettled(id, on: engine.inputNode, what: "loudness input")
        } else {
            format = engine.inputNode.inputFormat(forBus: 0)
        }
        let channels = Int(format.channelCount)
        let fs = format.sampleRate
        guard channels > 0, fs > 0 else {
            throw AudioError.message("Selected input device has no input channels.")
        }
        // Refuse rather than quietly metering a different input.
        for ch in config.programChannels + [config.micChannel].compactMap({ $0 }) where ch >= channels {
            throw AudioError.message("Input \(ch + 1) isn't on this device — it has \(channels) input\(channels == 1 ? "" : "s").")
        }

        var rebuilt = false
        analysisQueue.sync {
            if self.config != config || self.loudness?.sampleRate != fs {
                self.loudness = LoudnessMeter(sampleRate: fs, channelWeights: config.channelWeights)
                self.level = config.micChannel == nil ? nil : SoundLevelMeter(sampleRate: fs)
                self.config = config
                rebuilt = true
            }
            self.lastPublish = 0
            self.peakSincePublish = 0
            self.truePeakSincePublish = []
        }

        let program = config.programChannels
        let mic = config.micChannel
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            InputHeartbeat.shared.beat()
            guard let self, let data = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            let have = Int(buffer.format.channelCount)
            guard frames > 0 else { return }
            // Copy off the audio thread, then do the filtering on the analysis queue.
            let prog = program.map { ch in
                ch < have ? Array(UnsafeBufferPointer(start: data[ch], count: frames))
                          : [Float](repeating: 0, count: frames)
            }
            let micSamples = mic.flatMap { ch in
                ch < have ? Array(UnsafeBufferPointer(start: data[ch], count: frames)) : nil
            }
            self.analysisQueue.async { self.ingest(prog, micSamples, onSnapshot: onSnapshot) }
        }

        InputHeartbeat.shared.watch(engine)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw AudioError.message("Failed to start loudness engine: \(error.localizedDescription)")
        }
        self.engine = engine
        isRunning = true
        return rebuilt
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRunning = false
    }

    // MARK: Commands (run on the analysis queue, in order with the audio)

    func setIntegrating(_ on: Bool) {
        analysisQueue.async { self.loudness?.isIntegrating = on }
    }

    func resetIntegration() {
        analysisQueue.async {
            self.loudness?.resetIntegration()
            self.level?.resetLevels()
        }
    }

    /// Reads the mic's last 3 s for a calibrator check.
    func micReading(_ done: @escaping (SoundLevelMeter.Reading?) -> Void) {
        analysisQueue.async {
            let r = self.level?.reading
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Drop the meters so the next start builds fresh ones.
    func forget() {
        analysisQueue.async {
            self.loudness = nil
            self.level = nil
            self.config = nil
        }
    }

    // MARK: Analysis

    private func ingest(_ program: [[Float]], _ mic: [Float]?,
                        onSnapshot: @escaping (LoudnessSnapshot) -> Void) {
        guard let loudness else { return }
        loudness.process(program)
        for ch in program { for v in ch { peakSincePublish = max(peakSincePublish, abs(v)) } }
        let recent = loudness.recentTruePeakDBTP ?? []
        truePeakSincePublish = truePeakSincePublish.count == recent.count
            ? zip(truePeakSincePublish, recent).map { max($0, $1) } : recent
        if let mic, let level { level.process(mic) }

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPublish >= 0.1 else { return }
        lastPublish = now
        let peak = peakSincePublish
        let truePeakRecent = truePeakSincePublish
        peakSincePublish = 0
        truePeakSincePublish = []
        let snap = LoudnessSnapshot(
            momentary: loudness.momentary,
            shortTerm: loudness.shortTerm,
            integrated: loudness.integrated,
            range: loudness.loudnessRange,
            maxMomentary: loudness.maxMomentary,
            maxShortTerm: loudness.maxShortTerm,
            integratedSeconds: loudness.integratedSeconds,
            truePeakMax: loudness.truePeakDBTP ?? [],
            truePeakRecent: truePeakRecent,
            programPeakDBFS: peak > 0 ? 20 * log10(Double(peak)) : -.infinity,
            mic: level?.reading,
            sampleRate: loudness.sampleRate,
            isIntegrating: loudness.isIntegrating)
        DispatchQueue.main.async { onSnapshot(snap) }
    }
}

/// Observable state for the loudness tab. Its own ObservableObject, like `RTA`,
/// so the 10 Hz stream only redraws this tab.
final class LoudnessMonitor: ObservableObject {
    struct HistoryPoint {
        let time: Date
        let shortTerm: Double?
        let laeq1s: Double?
    }

    @Published private(set) var snapshot: LoudnessSnapshot?
    @Published private(set) var running = false
    @Published private(set) var error: String?
    /// The integrated reading has missing audio: metering stopped mid-show
    /// (tab left, sweep run) while integrating.
    @Published private(set) var hasGap = false
    @Published private(set) var history: [HistoryPoint] = []
    @Published private(set) var programClipHeld = false
    @Published private(set) var micClipHeld = false
    /// The console feed has carried nothing for a few seconds: wrong channel or muted send.
    @Published private(set) var feedSilent = false
    private var silence = SilenceDetector()
    /// Peak-hold markers for the Momentary and true-peak bars. Not @Published:
    /// the bars read them each frame.
    private(set) var momentaryHold = PeakHold()
    private(set) var truePeakHold: [PeakHold] = []
    @Published var calibrationMessage: String?

    // Settings, persisted.
    @Published var programFirstChannel: Int { didSet { save(); reconfigure() } }
    @Published var programStereo: Bool { didSet { save(); reconfigure() } }
    @Published var micEnabled: Bool { didSet { save(); reconfigure() } }
    @Published var micChannel: Int { didSet { save(); reconfigure() } }
    @Published var targetLUFS: Double { didSet { save() } }
    @Published var wideScale: Bool { didSet { save() } }
    @Published var limitDB: Double { didSet { save() } }
    /// dB(A) the PA was set to give at the target loudness (the paper's
    /// propagation-test calibration). Lines the two traces up on the history.
    @Published var paReferenceDB: Double { didSet { save() } }
    @Published var calibratorDB: Double { didSet { save() } }
    /// dB SPL = dBFS + offset. Nil = uncalibrated (readings shown in dBFS).
    @Published private(set) var micOffsetDB: Double? { didSet { save() } }

    static let historySeconds = 900

    private let engine = LoudnessEngine()
    private var deviceID: AudioDeviceID?
    private var lastHistory = Date.distantPast
    private var programClipUntil = Date.distantPast
    private var micClipUntil = Date.distantPast
    private let defaults = UserDefaults.standard
    private var loading = true

    init() {
        let d = UserDefaults.standard
        programFirstChannel = d.object(forKey: "loudness.programFirst") as? Int ?? 1
        programStereo = d.object(forKey: "loudness.programStereo") as? Bool ?? false
        micEnabled = d.object(forKey: "loudness.micEnabled") as? Bool ?? true
        micChannel = d.object(forKey: "loudness.micChannel") as? Int ?? 0
        targetLUFS = d.object(forKey: "loudness.target") as? Double ?? -23
        wideScale = d.object(forKey: "loudness.wideScale") as? Bool ?? false
        limitDB = d.object(forKey: "loudness.limit") as? Double ?? 100
        paReferenceDB = d.object(forKey: "loudness.paReference") as? Double ?? 100
        calibratorDB = d.object(forKey: "loudness.calibrator") as? Double ?? 94
        micOffsetDB = d.object(forKey: "loudness.micOffset") as? Double
        loading = false
    }

    var config: LoudnessConfig {
        LoudnessConfig(
            programChannels: programStereo ? [programFirstChannel, programFirstChannel + 1]
                                           : [programFirstChannel],
            micChannel: micEnabled ? micChannel : nil)
    }

    var isIntegrating: Bool { snapshot?.isIntegrating ?? true }

    // MARK: Lifecycle

    func start(inputDeviceID: AudioDeviceID?) {
        deviceID = inputDeviceID
        silence.reset()
        feedSilent = false
        do {
            let rebuilt = try engine.start(inputDeviceID: inputDeviceID, config: config) { [weak self] snap in
                self?.apply(snap)
            }
            if rebuilt {
                clearHolds()
                snapshot = nil
                history = []
                hasGap = false
            }
            running = true
            error = nil
        } catch {
            running = false
            self.error = "\(error)"
        }
    }

    func stop() {
        if running, snapshot?.isIntegrating == true, (snapshot?.integratedSeconds ?? 0) > 0 {
            hasGap = true
        }
        engine.stop()
        running = false
        feedSilent = false
    }

    private func reconfigure() {
        guard !loading else { return }
        // A channel change is a new measurement; the engine sees the new config
        // and rebuilds its meters.
        if running { start(inputDeviceID: deviceID) }
    }

    // MARK: Commands

    func toggleIntegrating() {
        let on = !isIntegrating
        engine.setIntegrating(on)
        snapshot?.isIntegrating = on
    }

    func resetIntegration() {
        engine.resetIntegration()
        clearHolds()
        history = []
        hasGap = false
        programClipUntil = .distantPast
        micClipUntil = .distantPast
    }

    func calibrateFromCalibrator() {
        guard micEnabled else { return }
        engine.micReading { [weak self] r in
            guard let self else { return }
            guard let r else {
                self.calibrationMessage = "Mic metering isn't running."
                return
            }
            switch SoundLevelCalibration.offset(lzeq3s: r.lzeq3s, spreadDB: r.lz3sSpreadDB,
                                                peakDBFS: r.recentPeakDBFS,
                                                referenceSPL: self.calibratorDB) {
            case .success(let offset):
                self.micOffsetDB = offset
                self.calibrationMessage = String(
                    format: "Calibrated: %.1f dB reads %.1f dBFS → offset %.1f dB.",
                    self.calibratorDB, r.lzeq3s ?? 0, offset)
            case .failure(let f):
                self.calibrationMessage = f.description
            }
        }
    }

    func setManualOffset(_ offset: Double?) {
        micOffsetDB = offset
        calibrationMessage = offset.map { String(format: "Offset set by hand: %.1f dB.", $0) }
    }

    // MARK: Updates

    private func apply(_ snap: LoudnessSnapshot) {
        hold(snap)
        snapshot = snap
        let now = Date()
        if snap.programPeakDBFS >= -0.1 { programClipUntil = now.addingTimeInterval(3) }
        if let p = snap.mic?.recentPeakDBFS, p >= -0.1 { micClipUntil = now.addingTimeInterval(3) }
        let pc = now < programClipUntil, mc = now < micClipUntil
        if pc != programClipHeld { programClipHeld = pc }
        if mc != micClipHeld { micClipHeld = mc }
        let quiet = silence.update(peakDB: snap.programPeakDBFS, now: InputHeartbeat.now)
        if quiet != feedSilent { feedSilent = quiet }

        if now.timeIntervalSince(lastHistory) >= 1 {
            lastHistory = now
            history.append(HistoryPoint(time: now, shortTerm: snap.shortTerm, laeq1s: snap.mic?.laeq1s))
            if history.count > Self.historySeconds { history.removeFirst(history.count - Self.historySeconds) }
        }
    }

    private func hold(_ snap: LoudnessSnapshot) {
        let t = InputHeartbeat.now
        if let m = snap.momentary { momentaryHold.push(m, at: t) }
        if truePeakHold.count != snap.truePeakRecent.count {
            truePeakHold = Array(repeating: PeakHold(), count: snap.truePeakRecent.count)
        }
        for i in truePeakHold.indices { truePeakHold[i].push(snap.truePeakRecent[i], at: t) }
    }

    private func clearHolds() {
        momentaryHold.reset()
        truePeakHold = []
    }

    /// Preview / offscreen render only.
    func injectForPreview(_ snap: LoudnessSnapshot, history: [HistoryPoint], offset: Double?) {
        var louder = snap
        louder.momentary = snap.momentary.map { $0 + 2.5 }
        louder.truePeakRecent = snap.truePeakRecent.map { $0 + 3 }
        hold(louder)    // so the render shows the markers above the bars
        snapshot = snap
        self.history = history
        micOffsetDB = offset
    }

    // MARK: Persistence

    private func save() {
        guard !loading else { return }
        defaults.set(programFirstChannel, forKey: "loudness.programFirst")
        defaults.set(programStereo, forKey: "loudness.programStereo")
        defaults.set(micEnabled, forKey: "loudness.micEnabled")
        defaults.set(micChannel, forKey: "loudness.micChannel")
        defaults.set(targetLUFS, forKey: "loudness.target")
        defaults.set(wideScale, forKey: "loudness.wideScale")
        defaults.set(limitDB, forKey: "loudness.limit")
        defaults.set(paReferenceDB, forKey: "loudness.paReference")
        defaults.set(calibratorDB, forKey: "loudness.calibrator")
        if let micOffsetDB { defaults.set(micOffsetDB, forKey: "loudness.micOffset") }
        else { defaults.removeObject(forKey: "loudness.micOffset") }
    }
}
