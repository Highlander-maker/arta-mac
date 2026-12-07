import XCTest
@testable import ArtaDSP

final class MeteringTests: XCTestCase {

    // MARK: InputHealth

    func testHealthyInputIsLeftAlone() {
        var h = InputHealth()
        h.started(at: 10, byUser: true)
        for t in stride(from: 10.5, through: 20, by: 0.5) {
            XCTAssertEqual(h.check(now: t, lastAudio: t - 0.04, reconfiguredAt: nil), .none)
        }
    }

    func testStallRestartsAfterTwoSeconds() {
        var h = InputHealth()
        h.started(at: 10, byUser: true)
        XCTAssertEqual(h.check(now: 15, lastAudio: 14, reconfiguredAt: nil), .none)
        XCTAssertEqual(h.check(now: 16, lastAudio: 14, reconfiguredAt: nil), .restart(.stalled, attempt: 1))
    }

    func testNothingEverArrivingCountsFromTheStart() {
        var h = InputHealth()
        h.started(at: 10, byUser: true)
        XCTAssertEqual(h.check(now: 11.9, lastAudio: nil, reconfiguredAt: nil), .none)
        XCTAssertEqual(h.check(now: 12, lastAudio: nil, reconfiguredAt: nil), .restart(.stalled, attempt: 1))
    }

    func testReconfigureWithNoAudioSinceRestartsSooner() {
        var h = InputHealth()
        h.started(at: 10, byUser: true)
        XCTAssertEqual(h.check(now: 20.5, lastAudio: 19.9, reconfiguredAt: 20), .none)
        XCTAssertEqual(h.check(now: 20.8, lastAudio: 19.9, reconfiguredAt: 20),
                       .restart(.reconfigured, attempt: 1))
    }

    func testReconfigureWithAudioStillFlowingIsIgnored() {
        var h = InputHealth()
        h.started(at: 10, byUser: true)
        XCTAssertEqual(h.check(now: 22, lastAudio: 21.9, reconfiguredAt: 20), .none)
    }

    func testGivesUpOnceAfterThreeFailedRestarts() {
        var h = InputHealth()
        h.started(at: 0, byUser: true)
        var actions: [InputHealth.Action] = []
        for t in stride(from: 0.5, through: 20, by: 0.5) {
            let a = h.check(now: t, lastAudio: nil, reconfiguredAt: nil)
            if a != .none {
                actions.append(a)
                if case .restart = a { h.started(at: t, byUser: false) }
            }
        }
        XCTAssertEqual(actions, [.restart(.stalled, attempt: 1), .restart(.stalled, attempt: 2),
                                 .restart(.stalled, attempt: 3), .giveUp])
    }

    func testAudioComingBackResetsTheCount() {
        var h = InputHealth()
        h.started(at: 0, byUser: true)
        XCTAssertEqual(h.check(now: 2, lastAudio: nil, reconfiguredAt: nil), .restart(.stalled, attempt: 1))
        XCTAssertEqual(h.check(now: 3, lastAudio: 2.9, reconfiguredAt: nil), .none)
        XCTAssertEqual(h.check(now: 6, lastAudio: 3.5, reconfiguredAt: nil), .restart(.stalled, attempt: 1))
    }

    // MARK: SilenceDetector

    func testSilenceNeedsThreeSecondsAndClearsOnSignal() {
        var d = SilenceDetector()
        XCTAssertFalse(d.update(peakDB: -106, now: 0))
        XCTAssertFalse(d.update(peakDB: -106, now: 2.9))
        XCTAssertTrue(d.update(peakDB: -.infinity, now: 3))
        XCTAssertFalse(d.update(peakDB: -30, now: 3.1))
        XCTAssertFalse(d.update(peakDB: -106, now: 3.2))
    }

    // MARK: PeakHold

    func testPeakHoldsThenFalls() {
        var p = PeakHold(holdSeconds: 1.5, fallDBPerSecond: 12)
        p.push(-10, at: 0)
        p.push(-20, at: 0.5)
        XCTAssertEqual(p.value(at: 1.5), -10, accuracy: 1e-9)
        XCTAssertEqual(p.value(at: 2.5), -22, accuracy: 1e-9)
    }

    func testPeakHoldTakesAHigherValueStraightAwayAndIgnoresSilence() {
        var p = PeakHold()
        XCTAssertEqual(p.value(at: 0), -.infinity)
        p.push(-.infinity, at: 0)
        XCTAssertEqual(p.value(at: 0), -.infinity)
        p.push(-18, at: 1)
        p.push(-6, at: 1.1)
        XCTAssertEqual(p.value(at: 1.2), -6, accuracy: 1e-9)
    }
}
