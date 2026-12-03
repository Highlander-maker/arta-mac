import Foundation
import SwiftUI
import ArtaDSP

/// Trial delay and the predicted sum, split out of `AppModel` so a slider drag
/// republishes only this object: the trial-delay row and the plot's moving
/// layer redraw, the rest of the window doesn't.
///
/// Dragging used to publish on AppModel itself, which re-ran the whole window's
/// body and then a 32k-bin phase rotation + complex sum + smoothing on the main
/// thread before the next slider event could land — the plot updated 6–15 times
/// a second (measured from a screen recording, 2 Dec 2026). Now the maths runs
/// on its own queue, latest-wins: while one result is being worked out further
/// slider moves just mark it stale, and the newest delay is computed next.
final class TrialDelayModel: ObservableObject {
    struct Inputs {
        var current: FRCurve?
        /// The overlay to sum against; nil = no Sum trace.
        var partner: FRCurve?
        /// The overlay whose arrival every curve's phase is drawn against, so
        /// phase traces that lie on top of each other really are aligned (see
        /// `AlignmentReferenceTests`). nil = each curve on its own arrival.
        var reference: FRCurve?
        var overlays: [FRCurve] = []
        var smoothing: Int = 6
    }

    /// Delay applied to the live curve, milliseconds. Signed — negative advances it.
    @Published var delayMs: Double = 0 {
        didSet { if delayMs != oldValue { requestAsync() } }
    }
    /// Level trim on the live curve before summing, dB.
    @Published var gainDB: Double = 0 {
        didSet { if gainDB != oldValue { requestAsync() } }
    }
    /// Polarity flip on the live curve before summing (Open Sound Meter's FLIP).
    @Published var inverted = false {
        didSet { if inverted != oldValue { requestAsync() } }
    }

    struct Trim: Equatable {
        var delayMs = 0.0
        var gainDB = 0.0
        var inverted = false
        var isIdentity: Bool { delayMs == 0 && gainDB == 0 && !inverted }
    }
    var trim: Trim { Trim(delayMs: delayMs, gainDB: gainDB, inverted: inverted) }
    /// The live curve as drawn: same magnitude, phase rotated by the trial delay.
    @Published private(set) var display: FRCurve?
    /// Predicted sum of the partner overlay and the delayed live curve.
    @Published private(set) var combined: FRCurve?
    /// The overlays as drawn: phase moved onto the common reference.
    @Published private(set) var overlays: [FRCurve] = []
    /// Name of the overlay the phase is referenced to, for the plot caption.
    @Published private(set) var referenceName: String?

    private var inputs = Inputs()
    /// Bumped whenever the inputs change, so a result worked out for an old
    /// measurement is never published over a new one.
    private var inputsVersion = 0
    private var requested = 0
    private var busy = false
    private let queue = DispatchQueue(label: "com.highlander.arta.trialdelay", qos: .userInteractive)

    /// New measurement, overlays, smoothing or Combine setting: recompute now,
    /// on the main thread, so the plot never shows a curve from the old inputs.
    func setInputs(_ new: Inputs) {
        inputs = new
        inputsVersion += 1
        overlays = new.overlays.map { Self.referenced($0, to: new.reference) }
        referenceName = new.reference?.name
        let r = Self.compute(new, trim: trim)
        display = r.display
        combined = r.combined
    }

    private func requestAsync() {
        requested += 1
        guard !busy else { return }   // the running job picks the newest delay up when it lands
        run()
    }

    private func run() {
        busy = true
        let ticket = requested, version = inputsVersion, inp = inputs, t = trim
        queue.async { [weak self] in
            let r = Self.compute(inp, trim: t)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if version == self.inputsVersion {
                    self.display = r.display
                    self.combined = r.combined
                }
                if ticket != self.requested { self.run() }
            }
        }
    }

    // MARK: Maths (pure; runs on the queue or the main thread)

    /// An overlay with its phase moved from its own arrival onto the reference's.
    static func referenced(_ c: FRCurve, to ref: FRCurve?) -> FRCurve {
        guard let ref, c.hasComplexSpectrum, c.arrivalSeconds != ref.arrivalSeconds else { return c }
        var out = c
        out.phaseDegrees = Summation.shiftedPhaseDegrees(
            c.phaseDegrees, frequencies: c.frequencies, seconds: c.arrivalSeconds - ref.arrivalSeconds)
        return out
    }

    /// Convenience for callers that only move the delay.
    static func compute(_ inp: Inputs, delayMs: Double) -> (display: FRCurve?, combined: FRCurve?) {
        compute(inp, trim: Trim(delayMs: delayMs))
    }

    static func compute(_ inp: Inputs, trim: Trim) -> (display: FRCurve?, combined: FRCurve?) {
        guard let cur = inp.current else { return (nil, nil) }
        guard cur.hasComplexSpectrum else { return (cur, nil) }

        // The live curve after delay, gain and polarity: H·k·e^(−jωτ) — for the sum.
        var hRe = cur.hRe, hIm = cur.hIm
        if trim.delayMs != 0 {
            let shifted = Summation.delayed(hRe: hRe, hIm: hIm, frequencies: cur.frequencies,
                                            seconds: trim.delayMs / 1000.0)
            hRe = shifted.re
            hIm = shifted.im
        }
        let k = Float((trim.inverted ? -1.0 : 1.0) * pow(10, trim.gainDB / 20))
        if k != 1 {
            for i in hRe.indices { hRe[i] *= k; hIm[i] *= k }
        }

        // As drawn: the (already smoothed) phase moved onto the common reference
        // and by the trial delay, flipped if asked — exact for a pure delay, and
        // no re-smoothing per drag step. Magnitude moves only with gain.
        let refShift = inp.reference.map { cur.arrivalSeconds - $0.arrivalSeconds } ?? 0
        var display = cur
        if !trim.isIdentity || refShift != 0 {
            display.hRe = hRe
            display.hIm = hIm
            display.phaseDegrees = Summation.shiftedPhaseDegrees(
                cur.phaseDegrees, frequencies: cur.frequencies,
                seconds: refShift + trim.delayMs / 1000.0, flip: trim.inverted)
            if trim.gainDB != 0 {
                let g = Float(trim.gainDB)
                display.magnitudesDB = cur.magnitudesDB.map { $0 + g }
            }
            if !trim.isIdentity {
                var parts = [String(format: "%+.2f ms", trim.delayMs)]
                if trim.gainDB != 0 { parts.append(String(format: "%+.1f dB", trim.gainDB)) }
                if trim.inverted { parts.append("flipped") }
                display.name = "Current " + parts.joined(separator: " ")
            }
        }

        guard let other = inp.partner,
              other.frequencies.count == cur.frequencies.count,
              let summed = Summation.sum(aRe: other.hRe, aIm: other.hIm, bRe: hRe, bIm: hIm)
        else { return (display, nil) }

        // Smoothed the same way the source curves are, so the three traces are
        // visually comparable — an unsmoothed sum drawn over two smoothed
        // sources reads as though the summation itself were ragged.
        let mags: [Float]
        if inp.smoothing > 0 {
            mags = Smoothing.powerToDB(Smoothing.fractionalOctave(
                power: Summation.power(re: summed.re, im: summed.im),
                sampleRate: cur.sampleRate, fftSize: cur.fftSize, n: inp.smoothing))
        } else {
            mags = Summation.magnitudeDB(re: summed.re, im: summed.im)
        }
        // On the same reference as everything else (the partner is the reference).
        let phase = Summation.smoothedPhaseDegrees(
            re: summed.re, im: summed.im, frequencies: cur.frequencies,
            removingDelay: (inp.reference ?? other).arrivalSeconds,
            sampleRate: cur.sampleRate, fftSize: cur.fftSize, n: inp.smoothing)
        let combined = FRCurve(name: "Sum", frequencies: cur.frequencies,
                               magnitudesDB: mags, color: PlotStyle.combined,
                               phaseDegrees: phase, isCombined: true)
        return (display, combined)
    }
}
