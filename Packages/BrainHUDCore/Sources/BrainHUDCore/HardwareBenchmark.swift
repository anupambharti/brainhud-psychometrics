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

    public init(capacity: Int = 0) {
        intervals.reserveCapacity(capacity)
        jitter.reserveCapacity(capacity)
    }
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

public struct BenchmarkDeviceMetadata: Sendable {
    public let deviceModel: String
    public let iOSVersion: String
    public let maxRefreshRateHz: Int
    public let lowPowerModeEnabled: Bool

    public init(deviceModel: String, iOSVersion: String, maxRefreshRateHz: Int, lowPowerModeEnabled: Bool) {
        self.deviceModel = deviceModel
        self.iOSVersion = iOSVersion
        self.maxRefreshRateHz = maxRefreshRateHz
        self.lowPowerModeEnabled = lowPowerModeEnabled
    }
}

public struct HardwareBenchmarkTableRow: Sendable {
    public let device: BenchmarkDeviceMetadata
    public let displayMode: String
    public let measurement: HardwareBenchmarkResult

    public init(device: BenchmarkDeviceMetadata, displayMode: String, measurement: HardwareBenchmarkResult) {
        self.device = device
        self.displayMode = displayMode
        self.measurement = measurement
    }

    public static func csv(rows: [Self]) -> String {
        let header = "device_model,ios_version,max_refresh_rate_hz,low_power_mode_enabled,device_display_mode,target_interval_ms,observed_interval_mean_ms,observed_interval_sd_ms,dropped_frame_rate_pct,software_timer_jitter_sd_ms,effective_latency_floor_ms"
        let locale = Locale(identifier: "en_US_POSIX")
        func escape(_ value: String) -> String {
            guard value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") else { return value }
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let lines = rows.map { row in
            let result = row.measurement
            let metrics = [result.observedMeanMS, result.observedSDMS, result.droppedFramePercent,
                           result.timerJitterSDMS, result.effectiveLatencyFloorMS]
            let metadata = [escape(row.device.deviceModel), escape(row.device.iOSVersion),
                            String(row.device.maxRefreshRateHz), String(row.device.lowPowerModeEnabled),
                            escape(row.displayMode), String(format: "%.2f", locale: locale, result.targetIntervalMS)]
            return (metadata + metrics.map { String(format: "%.6f", locale: locale, $0) }).joined(separator: ",")
        }
        return ([header] + lines).joined(separator: "\n") + "\n"
    }
}

#if os(iOS)
import Observation
import UIKit

@MainActor @Observable
public final class HardwareBenchmarkRunner {
    public static let frameGoal = 10_000
    public private(set) var frames = 0
    public private(set) var isRunning = false
    public private(set) var result: HardwareBenchmarkResult?
    @ObservationIgnored private var measurements = FrameMeasurements()
    @ObservationIgnored private var clock: DisplayClock?
    @ObservationIgnored private var previousIdleTimerDisabled: Bool?

    public init() {}

    public func start(mode: RefreshMode, onCompletion: ((HardwareBenchmarkResult?) -> Void)? = nil) {
        cancel()
        frames = 0
        result = nil
        measurements = FrameMeasurements(capacity: Self.frameGoal)
        previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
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
                onCompletion?(self.result)
            }
        }
        clock?.start()
    }

    public func cancel() {
        clock?.stop()
        clock = nil
        isRunning = false
        if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            self.previousIdleTimerDisabled = nil
        }
    }
}
#endif
