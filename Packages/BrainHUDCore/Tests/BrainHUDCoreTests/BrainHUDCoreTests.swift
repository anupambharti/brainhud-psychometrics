import XCTest
@testable import BrainHUDCore

final class BrainHUDCoreTests: XCTestCase {
    private let participant = UUID()

    private func session(_ times: [Double?], date: Date = Date(), participantID: UUID? = nil,
                         interrupted: Bool = false) -> Session {
        let trials = times.enumerated().map { index, time in
            SanitizationFilter.trial(index: index, onset: 0, response: time.map { $0 / 1000 })
        }
        return Session(participantID: participantID ?? participant, date: date, task: .vigilance,
                       refreshRateHz: 60, plannedTrials: trials.count, interrupted: interrupted, trials: trials)
    }

    func testFilteringAndGate() {
        XCTAssertEqual(SanitizationFilter.classify(reactionTimeMS: 149.999), .anticipatory)
        XCTAssertEqual(SanitizationFilter.classify(reactionTimeMS: 150), .valid)
        XCTAssertEqual(SanitizationFilter.classify(reactionTimeMS: 2000), .valid)
        XCTAssertEqual(SanitizationFilter.classify(reactionTimeMS: 2000.01), .timeout)
        XCTAssertEqual(SanitizationFilter.classify(reactionTimeMS: nil), .timeout)
        XCTAssertEqual(SanitizationFilter.classify(reactionTimeMS: .nan), .structuralMissing)

        let passing = session([100, 200, 300, 400, 500])
        XCTAssertEqual(SanitizationFilter.completionFraction(passing), 0.8)
        XCTAssertTrue(SanitizationFilter.isEligible(passing))
        XCTAssertEqual(SanitizationFilter.validReactionTimes(passing.trials).count, 4)
        XCTAssertFalse(SanitizationFilter.isEligible(session([100, nil, 400, 500, 600])))
        XCTAssertFalse(SanitizationFilter.isEligible(session([200, 300, 400, 500, 600], interrupted: true)))
        let missing = Trial(index: 2, onset: nil, response: nil, status: .structuralMissing)
        XCTAssertNil(missing.reactionTimeMS)
    }

    func testSevenDayRollingBaselineAndZScore() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let day: Double = 86_400
        let sessions = [
            session([280, 320], date: now - day),
            session([380, 420], date: now - 7 * day),
            session([500, 600], date: now - 7 * day - 1),
            session([800, 900], date: now),
            session([800, 900], date: now - day, participantID: UUID()),
            session([100, nil], date: now - day)
        ]
        let baseline = try XCTUnwrap(AnalyticsEngine.rollingBaseline(sessions: sessions, asOf: now, participantID: participant))
        XCTAssertEqual(baseline.sessionCount, 2)
        XCTAssertEqual(baseline.meanRT, 350, accuracy: 0.00001)
        XCTAssertEqual(baseline.rtSD, 50, accuracy: 0.00001)
        XCTAssertEqual(baseline.meanCV, (20.0 / 300 + 20.0 / 400) / 2, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(AnalyticsEngine.zScore(450, mean: 350, sd: 50)), 2)
        XCTAssertNil(AnalyticsEngine.zScore(450, mean: 350, sd: 0))
    }

    func testBatteryBounds() throws {
        let baseline = Baseline(meanRT: 500, rtSD: 0, meanCV: 0.1, cvSD: 0, meanTimeoutFraction: 0,
                                timeoutSD: 0, sessionCount: 1)
        let fast = try XCTUnwrap(SessionMetrics(session: session([150, 150, 150, 150])))
        let slow = try XCTUnwrap(SessionMetrics(session: session([1500, 1800, 1900, 2000])))
        XCTAssertEqual(AnalyticsEngine.mentalBattery(metrics: fast, baseline: baseline), 100)
        XCTAssertEqual(AnalyticsEngine.mentalBattery(metrics: slow, baseline: baseline), 0)
    }

    func testExGaussianRecovery() throws {
        var generator = SeededGenerator()
        let values = (0..<3000).map { _ in
            let normal = sqrt(-2 * log(generator.uniform())) * cos(2 * .pi * generator.uniform())
            let exponential = -log(generator.uniform())
            return 300 + 35 * normal + 80 * exponential
        }
        let fit = try XCTUnwrap(ExGaussianMLE.fit(values))
        XCTAssertEqual(fit.mu, 300, accuracy: 8)
        XCTAssertEqual(fit.sigma, 35, accuracy: 7)
        XCTAssertEqual(fit.tau, 80, accuracy: 10)
        XCTAssertNil(ExGaussianMLE.fit([1, 2, 3]))
    }

    func testBenchmarkMathAndExport() throws {
        var frames = FrameMeasurements()
        frames.append(displayTimestamp: 0, timerTimestamp: 0)
        frames.append(displayTimestamp: 1.0 / 60, timerTimestamp: 1.0 / 60)
        frames.append(displayTimestamp: 3.0 / 60, timerTimestamp: 3.0 / 60)
        let result = try XCTUnwrap(frames.result(mode: "60 Hz Cap", targetHz: 60))
        XCTAssertEqual(result.frameCount, 2)
        XCTAssertEqual(result.observedMeanMS, 25, accuracy: 0.00001)
        XCTAssertEqual(result.droppedFramePercent, 100.0 / 3, accuracy: 0.00001)
        XCTAssertEqual(result.timerJitterSDMS, 0, accuracy: 0.00001)
        XCTAssertTrue(result.csv.contains("60 Hz Cap,2,"))
        let device = BenchmarkDeviceMetadata(deviceModel: "iPhone18,2", iOSVersion: "27.3",
                                             maxRefreshRateHz: 120, lowPowerModeEnabled: false)
        let row = HardwareBenchmarkTableRow(device: device, displayMode: "60 Hz Standard", measurement: result)
        let csv = HardwareBenchmarkTableRow.csv(rows: [row])
        XCTAssertTrue(csv.hasPrefix("device_model,ios_version,max_refresh_rate_hz,low_power_mode_enabled,device_display_mode,"))
        XCTAssertTrue(csv.contains("\"iPhone18,2\",27.3,120,false,60 Hz Standard,16.67,25.000000,8.333333,33.333333,0.000000,25.000000"))
    }

    func testResearchExportPreservesMissingness() throws {
        let record = session([220, nil, 100, 450, 2001])
        let csv = try ResearchExport.files(sessions: [record], batteryScores: [:], json: false)
        let raw = try XCTUnwrap(String(data: XCTUnwrap(csv["raw_trials.csv"]), encoding: .utf8))
        XCTAssertTrue(raw.contains(",,timeout,"))
        XCTAssertTrue(raw.contains(",anticipatory,"))
        XCTAssertTrue(raw.contains(record.id.uuidString))
        let json = try ResearchExport.files(sessions: [record], batteryScores: [:], json: true)
        XCTAssertEqual(Set(json.keys), ["sessions.json", "raw_trials.json"])
    }
}

private struct SeededGenerator {
    private var state: UInt64 = 123_456_789

    mutating func uniform() -> Double {
        state = 2862933555777941757 &* state &+ 3037000493
        return (Double(state >> 11) + 0.5) / 9_007_199_254_740_992
    }
}
