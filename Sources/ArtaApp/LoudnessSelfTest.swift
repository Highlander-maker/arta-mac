import AVFoundation
import ArtaDSP
import Foundation

/// `smARTA --loudness-selftest`: runs the real capture path (tap → channel copy →
/// meters) on a named input for a few seconds and prints what the tab would show.
/// For checking the end-to-end chain with a known signal, e.g. a −23 dBFS 1 kHz
/// tone played into BlackHole. Not reachable from the UI.
///   ARTA_LOUD_DEVICE  input device name contains this (default "BlackHole")
///   ARTA_LOUD_SECONDS how long to run (default 8)
enum LoudnessSelfTest {
    static func run() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["ARTA_LOUD_FILE"] { runFile(path); return }
        let want = env["ARTA_LOUD_DEVICE"] ?? "BlackHole"
        let seconds = Double(env["ARTA_LOUD_SECONDS"] ?? "") ?? 8
        guard let dev = AudioDevices.all().first(where: { $0.inputChannels > 0 && $0.name.contains(want) }) else {
            print("no input device matching \(want)")
            return
        }
        print("device: \(dev.name)")
        let engine = LoudnessEngine()
        var last: LoudnessSnapshot?
        do {
            try engine.start(inputDeviceID: dev.id,
                             config: LoudnessConfig(programChannels: [0, 1], micChannel: 0)) { last = $0 }
        } catch {
            print("start failed: \(error)")
            return
        }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            guard let s = last else { print("(no snapshot yet)"); continue }
            func f(_ v: Double?) -> String { v.map { String(format: "%6.2f", $0) } ?? "    — " }
            print("M \(f(s.momentary))  S \(f(s.shortTerm))  I \(f(s.integrated))  TP \(s.truePeakMax.map { String(format: "%.2f", $0) })  peak \(String(format: "%.2f", s.programPeakDBFS))  LAeq1s \(f(s.mic?.laeq1s))  LZ3s \(f(s.mic?.lzeq3s))  t \(String(format: "%.1f", s.integratedSeconds))")
        }
        engine.stop()
    }

    /// `ARTA_LOUD_FILE=x.wav`: meter a file with the same ArtaDSP meters the tab
    /// uses, for comparing against another R 128 implementation on identical input.
    static func runFile(_ path: String) {
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let fmt = file.processingFormat
            let ch = Int(fmt.channelCount)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else { return }
            try file.read(into: buf)
            let n = Int(buf.frameLength)
            let chans = (0..<ch).map { Array(UnsafeBufferPointer(start: buf.floatChannelData![$0], count: n)) }
            guard let m = LoudnessMeter(sampleRate: fmt.sampleRate, channelWeights: Array(repeating: 1, count: ch)),
                  let level = SoundLevelMeter(sampleRate: fmt.sampleRate) else { return }
            m.process(chans)
            level.process(chans[0])
            let r = level.reading
            print(String(format: "file %@: %d ch, %.0f Hz, %.1f s", (path as NSString).lastPathComponent, ch, fmt.sampleRate, Double(n) / fmt.sampleRate))
            print(String(format: "I %.2f LUFS  LRA %.2f LU  maxM %.2f  maxS %.2f  TP %@ dBTP",
                         m.integrated ?? .nan, m.loudnessRange ?? .nan, m.maxMomentary, m.maxShortTerm,
                         (m.truePeakDBTP ?? []).map { String(format: "%.2f", $0) }.joined(separator: " / ")))
            print(String(format: "ch1: LAeq total %.2f  LCeq total %.2f  (dB re FS sine)", r.laeqTotal ?? .nan, r.lceqTotal ?? .nan))
        } catch {
            print("read failed: \(error)")
        }
    }
}
