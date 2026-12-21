import Foundation

public struct HardwareBenchmarkResult: Codable, Sendable {
    public let mode: String
    public let frameCount: Int
    public let targetIntervalMS: Double
    public let observedMeanMS: Double
    public let observedSDMS: Double
    public let droppedFramePercent: Double
    public let timerJitterSDMS: Double
    public let effectiveLatencyFloorMS: Double

    public var csv: String {
        let header = "mode,frame_count,target_interval_ms,observed_mean_interval_ms,observed_sd_interval_ms,dropped_frame_percent,timer_jitter_sd_ms,effective_latency_floor_ms"
        let numbers = [targetIntervalMS, observedMeanMS, observedSDMS, droppedFramePercent, timerJitterSDMS, effectiveLatencyFloorMS]
        return header + "\n" + mode + "," + String(frameCount) + "," + numbers.map {
            String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), $0)
        }.joined(separator: ",") + "\n"
    }
}

public struct FrameMeasurements: Sendable {
    private var previousDisplay: Double?
    private var previousTimer: Double?
    private var intervals: [Double] = []
    private var jitter: [Double] = []

    public init() {}
    public var count: Int { intervals.count }

    public mutating func append(displayTimestamp: Double, timerTimestamp: Double) {
        defer {
            previousDisplay = displayTimestamp
            previousTimer = timerTimestamp
        }
        guard let previousDisplay, let previousTimer else { return }
        let interval = (displayTimestamp - previousDisplay) * 1000
        guard interval > 0, interval.isFinite else { return }
        intervals.append(interval)
        jitter.append((timerTimestamp - previousTimer) * 1000 - interval)
    }

    public func result(mode: String, targetHz: Int) -> HardwareBenchmarkResult? {
        guard targetHz > 0, let mean = AnalyticsEngine.mean(intervals),
              let sd = AnalyticsEngine.standardDeviation(intervals),
              let jitterSD = AnalyticsEngine.standardDeviation(jitter) else { return nil }
        let target = 1000 / Double(targetHz)
        let missed = intervals.reduce(0.0) { $0 + max(0, ($1 / target).rounded() - 1) }
        let expected = Double(count) + missed
        return HardwareBenchmarkResult(mode: mode, frameCount: count, targetIntervalMS: target,
            observedMeanMS: mean, observedSDMS: sd, droppedFramePercent: missed / expected * 100,
            timerJitterSDMS: jitterSD, effectiveLatencyFloorMS: mean)
    }
}

#if os(iOS)
import Observation

@MainActor @Observable
public final class HardwareBenchmarkRunner {
    public static let frameGoal = 10_000
    public private(set) var frames = 0
    public private(set) var isRunning = false
    public private(set) var result: HardwareBenchmarkResult?
    private var measurements = FrameMeasurements()
    private var clock: DisplayClock?

    public init() {}

    public func start(mode: RefreshMode) {
        cancel()
        frames = 0
        result = nil
        measurements = FrameMeasurements()
        isRunning = true
        clock = DisplayClock(mode: mode) { [weak self] display, _, timer in
            guard let self else { return }
            self.measurements.append(displayTimestamp: display, timerTimestamp: timer)
            // Batch observable progress updates so the UI does not render on every frame.
            if self.measurements.count % 60 == 0 { self.frames = self.measurements.count }
            if self.measurements.count == Self.frameGoal {
                self.frames = self.measurements.count
                self.result = self.measurements.result(mode: mode.rawValue, targetHz: mode.targetHz)
                self.cancel()
            }
        }
        clock?.start()
    }

    public func cancel() {
        clock?.stop()
        clock = nil
        isRunning = false
    }
}
#endif
