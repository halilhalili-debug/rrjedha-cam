import XCTest
@testable import RrjedhaCam

final class AdaptiveBitrateTests: XCTestCase {
    private func makeController(initial: Int, min: Int = 500_000, max: Int = 6_000_000) -> AdaptiveBitrateController {
        AdaptiveBitrateController(config: .init(minBitrate: min, maxBitrate: max, initialBitrate: initial, audioBitrate: 128_000))
    }

    private func sample(_ time: Double, backlog: Double, throughput: Double = 0,
                        rtt: Double? = nil, minRtt: Double? = nil) -> ABRSample {
        ABRSample(time: time, backlogSeconds: backlog, throughputBps: throughput, rttMs: rtt, minRttMs: minRtt)
    }

    func testHeavyCongestionCutsBitrateQuickly() {
        let abr = makeController(initial: 4_000_000)
        XCTAssertEqual(abr.update(sample(0, backlog: 3)), 2_400_000)
    }

    func testHeavyCongestionRespectsMeasuredThroughput() {
        let abr = makeController(initial: 4_000_000)
        // video ≈ (1.128M - 128k) × 0.9 = 900k → objektivi ≤ 720k
        XCTAssertEqual(abr.update(sample(0, backlog: 3, throughput: 1_128_000)), 720_000)
    }

    func testNeverGoesBelowMinimum() {
        let abr = makeController(initial: 600_000)
        XCTAssertEqual(abr.update(sample(0, backlog: 3)), 500_000)
        XCTAssertNil(abr.update(sample(1, backlog: 3)))
        XCTAssertEqual(abr.currentBitrate, 500_000)
    }

    func testStableNetworkRaisesBitrateGradually() {
        let abr = makeController(initial: 2_000_000)
        XCTAssertEqual(abr.update(sample(0, backlog: 0)), 2_140_000)
        XCTAssertNil(abr.update(sample(1, backlog: 0)))      // të paktën 2 s mes ngritjeve
        XCTAssertNotNil(abr.update(sample(2, backlog: 0.1)))
    }

    func testNeverExceedsMaximum() {
        let abr = makeController(initial: 5_950_000)
        XCTAssertEqual(abr.update(sample(0, backlog: 0)), 6_000_000)
        XCTAssertNil(abr.update(sample(10, backlog: 0)))
    }

    func testFailedIncreaseDoublesStableWindow() {
        let abr = makeController(initial: 2_000_000)
        XCTAssertNotNil(abr.update(sample(0, backlog: 0)))   // ngritje
        XCTAssertNotNil(abr.update(sample(1, backlog: 1.5))) // mbingarkesë menjëherë pas saj
        for t in 2...12 {
            XCTAssertNil(abr.update(sample(Double(t), backlog: 0)), "s’duhet ngritur te t=\(t)")
        }
        XCTAssertNotNil(abr.update(sample(13, backlog: 0)))  // 12 s pas uljes (6 s × 2)
    }

    func testInflatedRTTCountsAsCongestion() {
        let abr = makeController(initial: 3_000_000)
        XCTAssertEqual(abr.update(sample(0, backlog: 0, rtt: 400, minRtt: 50)), 2_400_000)
    }
}

final class QualityLadderTests: XCTestCase {
    func testLevelsFor1080p60() {
        let ladder = QualityLadder(maxShortSide: 1080, fps: 60, codec: .h264, maxBitrate: 20_000_000,
                                   allowFps: true, allowResolution: true)
        XCTAssertEqual(ladder.levels, [
            QualityLevel(shortSide: 1080, fps: 60),
            QualityLevel(shortSide: 1080, fps: 30),
            QualityLevel(shortSide: 720, fps: 30),
            QualityLevel(shortSide: 540, fps: 30),
            QualityLevel(shortSide: 360, fps: 30),
            QualityLevel(shortSide: 360, fps: 15)
        ])
    }

    func testSingleLevelNeverChanges() {
        var ladder = QualityLadder(maxShortSide: 720, fps: 30, codec: .h264, maxBitrate: 4_000_000,
                                   allowFps: false, allowResolution: false)
        XCTAssertEqual(ladder.levels.count, 1)
        XCTAssertNil(ladder.evaluate(bitrate: 100_000, now: 100))
    }

    func testStepsDownAndBackUpWithCooldown() {
        var ladder = QualityLadder(maxShortSide: 1080, fps: 60, codec: .h264, maxBitrate: 20_000_000,
                                   allowFps: true, allowResolution: true)
        // 1 Mbps nuk mjafton as për 1080p30 → zbret drejt e në 720p30.
        XCTAssertEqual(ladder.evaluate(bitrate: 1_000_000, now: 0), QualityLevel(shortSide: 720, fps: 30))
        // Brenda 8 sekondave nuk ndryshon.
        XCTAssertNil(ladder.evaluate(bitrate: 5_000_000, now: 1))
        // Pas pritjes ngjitet vetëm një shkallë në herë.
        XCTAssertEqual(ladder.evaluate(bitrate: 5_000_000, now: 9), QualityLevel(shortSide: 1080, fps: 30))
    }
}

final class StreamSettingsTests: XCTestCase {
    private func assertSize(_ shortSide: Int, _ orientation: StreamOrientation, _ width: Int32, _ height: Int32,
                            line: UInt = #line) {
        let size = StreamSettings.dimensions(shortSide: shortSide, orientation: orientation)
        XCTAssertEqual(size.width, width, line: line)
        XCTAssertEqual(size.height, height, line: line)
    }

    func testDimensionsAreEven16by9() {
        assertSize(1080, .landscapeRight, 1920, 1080)
        assertSize(720, .portrait, 720, 1280)
        assertSize(540, .landscapeLeft, 960, 540)
    }

    func testNormalizedKeepsBitratesConsistent() {
        var settings = StreamSettings()
        settings.minBitrateKbps = 8000
        settings.maxBitrateKbps = 3000
        settings.initialBitrateKbps = 100
        settings.fps = 48
        let fixed = settings.normalized()
        XCTAssertEqual(fixed.fps, 30)
        XCTAssertLessThanOrEqual(fixed.minBitrateKbps, fixed.initialBitrateKbps)
        XCTAssertLessThanOrEqual(fixed.initialBitrateKbps, fixed.maxBitrateKbps)
    }

    func testSettersKeepOrder() {
        var settings = StreamSettings()
        settings.setMinBitrate(7000)
        XCTAssertEqual(settings.maxBitrateKbps, 7000)
        XCTAssertEqual(settings.initialBitrateKbps, 7000)
        settings.setMaxBitrate(1000)
        XCTAssertEqual(settings.minBitrateKbps, 1000)
        XCTAssertEqual(settings.initialBitrateKbps, 1000)
    }
}
