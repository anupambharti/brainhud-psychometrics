import SwiftUI
import Observation
import UIKit
import Darwin
import BrainHUDCore

@MainActor @Observable
final class AutoBenchmarkController {
    enum Phase: Equatable {
        case waiting, running, completed, failed
    }

    let runner = HardwareBenchmarkRunner()
    private(set) var phase: Phase = .waiting
    private(set) var mode: RefreshMode = .sixtyHz
    private(set) var rows: [HardwareBenchmarkTableRow] = []
    private(set) var message = "Waiting for the foreground display"
    private var device: BenchmarkDeviceMetadata?
    private var previousIdleTimerDisabled: Bool?

    var modeLabel: String {
        mode == .sixtyHz ? "60 Hz Standard" : "120 Hz ProMotion"
    }

    func start(screen: UIScreen) {
        guard phase == .waiting else { return }
        #if targetEnvironment(simulator)
        fail("Automatic hardware measurements require a physical iPhone.")
        #else
        let metadata = deviceMetadata(screen: screen)
        guard metadata.maxRefreshRateHz >= 120 else {
            fail("The active physical display reports only \(metadata.maxRefreshRateHz) Hz. Check Limit Frame Rate and display settings.")
            return
        }
        guard !metadata.lowPowerModeEnabled else {
            fail("Low Power Mode is enabled. Turn it off and relaunch the benchmark.")
            return
        }
        device = metadata
        previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        phase = .running
        log("BENCHMARK_DEVICE model=\(metadata.deviceModel) iOS=\(metadata.iOSVersion) maxHz=\(metadata.maxRefreshRateHz) lowPower=\(metadata.lowPowerModeEnabled)")
        run(.sixtyHz)
        #endif
    }

    func interrupt() {
        guard phase == .running else { return }
        fail("Benchmark interrupted because BrainHUD left the foreground. Relaunch to obtain consecutive measurements.")
    }

    private func run(_ selectedMode: RefreshMode) {
        mode = selectedMode
        message = "Capturing 10,000 consecutive frame intervals"
        log("BENCHMARK_START mode=\(modeLabel) frames=\(HardwareBenchmarkRunner.frameGoal)")
        runner.start(mode: selectedMode) { [weak self] result in
            self?.finishMode(result)
        }
    }

    private func finishMode(_ result: HardwareBenchmarkResult?) {
        guard phase == .running, let device, let result,
              result.frameCount == HardwareBenchmarkRunner.frameGoal else {
            fail("The benchmark did not produce all 10,000 frame intervals.")
            return
        }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            fail("Low Power Mode became enabled during the benchmark.")
            return
        }
        rows.append(HardwareBenchmarkTableRow(device: device, displayMode: modeLabel, measurement: result))
        log("BENCHMARK_MODE_COMPLETE mode=\(modeLabel) frames=\(result.frameCount) mean_ms=\(result.observedMeanMS)")
        if mode == .sixtyHz {
            run(.proMotion)
        } else {
            writeCSV()
        }
    }

    private func writeCSV() {
        let csv = HardwareBenchmarkTableRow.csv(rows: rows)
        do {
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            try Data(csv.utf8).write(to: documents.appendingPathComponent("hardware_benchmark.csv"), options: .atomic)
            phase = .completed
            message = "Saved Documents/hardware_benchmark.csv"
            restoreIdleTimer()
            log("===CSV_START===\n" + csv + "===CSV_END===")
        } catch {
            fail("Could not write hardware_benchmark.csv: \(error.localizedDescription)")
        }
    }

    private func fail(_ reason: String) {
        runner.cancel()
        phase = .failed
        message = reason
        restoreIdleTimer()
        log("BENCHMARK_ERROR \(reason)")
    }

    private func restoreIdleTimer() {
        if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            self.previousIdleTimerDisabled = nil
        }
    }

    private func deviceMetadata(screen: UIScreen) -> BenchmarkDeviceMetadata {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return BenchmarkDeviceMetadata(deviceModel: model, iOSVersion: UIDevice.current.systemVersion,
                                       maxRefreshRateHz: screen.maximumFramesPerSecond,
                                       lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    func reportProgress() {
        guard phase == .running, runner.frames > 0 else { return }
        log("BENCHMARK_PROGRESS mode=\(modeLabel) frames=\(runner.frames)/\(HardwareBenchmarkRunner.frameGoal)")
    }

    private func log(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}

struct AutoBenchmarkView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller = AutoBenchmarkController()

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Label("Hardware chronometry", systemImage: "speedometer")
                .font(.title.bold()).foregroundStyle(HUD.cyan)
            Text(controller.phase == .completed ? "Benchmark complete" : controller.modeLabel)
                .font(.title2.bold())
            if controller.phase == .running {
                ProgressView(value: Double(controller.runner.frames), total: Double(HardwareBenchmarkRunner.frameGoal))
                Text("\(controller.runner.frames.formatted()) / 10,000 intervals")
                    .font(.title3.monospacedDigit())
            }
            ForEach(controller.rows.indices, id: \.self) { index in
                let row = controller.rows[index]
                HUDCard {
                    Text(row.displayMode).font(.headline)
                    Text("\(row.measurement.observedMeanMS, specifier: "%.6f") ms")
                        .font(.title2.monospacedDigit())
                }
            }
            Text(controller.message)
                .foregroundStyle(controller.phase == .failed ? HUD.coral : HUD.subdued)
            Spacer()
        }
        .padding(24)
        .hudBackground()
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }) {
                    controller.start(screen: scene.screen)
                }
            } else {
                controller.interrupt()
            }
        }
        .onChange(of: controller.runner.frames / 1000) { _, _ in controller.reportProgress() }
        .onDisappear { controller.interrupt() }
    }
}
