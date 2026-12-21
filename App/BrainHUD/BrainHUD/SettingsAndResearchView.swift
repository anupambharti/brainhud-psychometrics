import SwiftUI
import UIKit
import BrainHUDCore

struct SettingsAndResearchView: View {
    let store: ResearchStore
    let sleep: SleepMonitor
    @AppStorage("sleepEnabled") private var sleepEnabled = false
    @AppStorage("onboardingComplete") private var onboardingComplete = false
    @State private var showDelete = false
    @State private var error: String?
    @State private var exporting = false
    @State private var sharing: SharedFiles?
    @State private var requestingSleep = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HUDCard {
                    Label("Research data", systemImage: "folder").font(.headline)
                    Text("Export session summaries and raw trials under your anonymous participant UUID. Missing responses remain empty.")
                        .font(.subheadline).foregroundStyle(HUD.subdued)
                    Button { export(json: false) } label: { row("Export CSV files", icon: "square.and.arrow.up") }
                        .disabled(exporting)
                    Divider()
                    Button { export(json: true) } label: { row("Export JSON files", icon: "curlybraces.square") }
                        .disabled(exporting)
                    if exporting { ProgressView("Preparing export") }
                    Divider()
                    NavigationLink {
                        HardwareBenchmarkView()
                    } label: { row("Run Hardware Timing Benchmark", icon: "speedometer", detail: "60 Hz / 120 Hz") }
                }
                HUDCard {
                    Label("Apple Health", systemImage: "heart.text.square").font(.headline)
                    Toggle("Sleep duration", isOn: Binding(get: { sleepEnabled }, set: changeSleep))
                        .disabled(requestingSleep || !sleep.available)
                    Text("Optional read-only access for sleep trends. You can manage Health permissions in Settings.")
                        .font(.caption).foregroundStyle(HUD.subdued)
                    if let message = sleep.message { Text(message).font(.caption).foregroundStyle(HUD.amber) }
                }
                HUDCard {
                    Label("Privacy", systemImage: "lock.shield").font(.headline)
                    Text("Records are stored on this device. Deleting them also resets calibration and the participant UUID.")
                        .font(.subheadline).foregroundStyle(HUD.subdued)
                    Button(role: .destructive) { showDelete = true } label: {
                        Label("Delete all data", systemImage: "trash").foregroundStyle(HUD.coral)
                    }
                }
                HUDCard {
                    Label("About & open science", systemImage: "book.closed").font(.headline)
                    Text("BrainHUD: Mental Battery Test").font(.subheadline.bold())
                    Text("Version 1.0 • MIT License • Anupam Bharti").font(.caption).foregroundStyle(HUD.subdued)
                    Text("BrainHUD is not a medical device. Its experimental scores are intended for wellness and research.")
                        .font(.caption).foregroundStyle(HUD.subdued)
                    Link(destination: URL(string: "https://github.com/anupambharti/brainhud-psychometrics")!) {
                        row("Source & research methods", icon: "arrow.up.right")
                    }
                    Divider()
                    Link(destination: URL(string: "https://orcid.org/0009-0001-8420-008X")!) {
                        row("Researcher ORCID", icon: "person.crop.circle")
                    }
                    Text("PsyArXiv DOI pending").font(.caption).foregroundStyle(HUD.subdued)
                }
            }
            .padding(22)
        }
        .hudBackground()
        .navigationTitle("Settings & Research")
        .alert("Delete all BrainHUD data?", isPresented: $showDelete) {
            Button("Delete all data", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved sessions will be permanently deleted and onboarding will restart.")
        }
        .alert("Unable to complete action", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .sheet(item: $sharing, onDismiss: { sharing = nil }) { files in
            ShareActivity(items: files.urls)
                .presentationDetents([.medium, .large])
        }
    }

    private func row(_ title: String, icon: String, detail: String? = nil) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(HUD.cyan).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline).foregroundStyle(HUD.white)
                if let detail { Text(detail).font(.caption).foregroundStyle(HUD.subdued) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(HUD.subdued)
        }
        .padding(.vertical, 5)
    }

    private func export(json: Bool) {
        exporting = true
        let sessions = store.records.map(\.session)
        let scores = Dictionary(uniqueKeysWithValues: store.records.compactMap { record in
            record.battery.map { (record.id, $0) }
        })
        Task {
            do {
                let files = try await Task.detached(priority: .userInitiated) {
                    try ResearchExport.files(sessions: sessions, batteryScores: scores, json: json)
                }.value
                sharing = SharedFiles(urls: try LocalExport.write(files))
            } catch {
                self.error = error.localizedDescription
            }
            exporting = false
        }
    }

    private func changeSleep(_ enable: Bool) {
        if enable {
            requestingSleep = true
            Task {
                sleepEnabled = await sleep.request()
                requestingSleep = false
            }
        } else {
            sleepEnabled = false
            sleep.clear()
        }
    }

    private func delete() {
        do {
            try store.deleteAll()
            sleepEnabled = false
            sleep.clear()
            onboardingComplete = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareActivity: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in LocalExport.remove(items) }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct HardwareBenchmarkView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var runner = HardwareBenchmarkRunner()
    @State private var mode = RefreshMode.sixtyHz
    @State private var maxHz = 60
    @State private var sharing: SharedFiles?
    @State private var error: String?
    @State private var cancelled = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HUDCard {
                    Text("Table 1 hardware benchmark").font(.title2.bold())
                    Text("Capture 10,000 consecutive frame intervals using CADisplayLink. Keep this screen active while the test runs.")
                        .font(.subheadline).foregroundStyle(HUD.subdued)
                    Text("Display capability: \(maxHz) Hz").font(.caption.monospaced()).foregroundStyle(HUD.cyan)
                    Picker("Refresh mode", selection: $mode) {
                        ForEach(RefreshMode.allCases) { value in
                            Text(value.rawValue).tag(value)
                                .disabled(value == .proMotion && maxHz < 120)
                        }
                    }
                    .pickerStyle(.segmented).disabled(runner.isRunning)
                    if maxHz < 120 {
                        Text("120 Hz mode requires a ProMotion display.").font(.caption).foregroundStyle(HUD.subdued)
                    }
                    if runner.isRunning {
                        ProgressView(value: Double(runner.frames), total: Double(HardwareBenchmarkRunner.frameGoal))
                        Text("\(runner.frames.formatted()) / 10,000 frames").font(.headline.monospaced())
                        Button("Cancel", role: .cancel) { stop() }.foregroundStyle(HUD.amber)
                    } else {
                        Button("Run benchmark") {
                            cancelled = false
                            runner.start(mode: mode)
                        }
                        .buttonStyle(PrimaryButton())
                        .disabled(mode == .proMotion && maxHz < 120)
                    }
                    if cancelled {
                        Text("Run cancelled. Start again to capture a consecutive sample.").font(.caption).foregroundStyle(HUD.amber)
                    }
                }
                if let result = runner.result {
                    HUDCard {
                        Text("Benchmark results").font(.title2.bold())
                        metric("Target interval", value: result.targetIntervalMS, suffix: "ms")
                        metric("Observed mean interval", value: result.observedMeanMS, suffix: "ms")
                        metric("Observed interval SD", value: result.observedSDMS, suffix: "ms")
                        metric("Estimated dropped frames", value: result.droppedFramePercent, suffix: "%")
                        metric("Software timer jitter SD", value: result.timerJitterSDMS, suffix: "ms")
                        metric("Effective latency floor", value: result.effectiveLatencyFloorMS, suffix: "ms")
                        Button {
                            do {
                                sharing = SharedFiles(urls: try LocalExport.write(["hardware_benchmark.csv": Data(result.csv.utf8)]))
                            } catch { self.error = error.localizedDescription }
                        } label: { Label("Share hardware_benchmark.csv", systemImage: "square.and.arrow.up") }
                        .buttonStyle(PrimaryButton())
                    }
                }
                Text("Frame intervals and software timestamps measure the display scheduling cadence. Physical touch-to-photon latency requires external instrumentation.")
                    .font(.footnote).foregroundStyle(HUD.subdued)
            }
            .padding(22)
        }
        .hudBackground()
        .navigationTitle("Hardware timing")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) {
                maxHz = scene.screen.maximumFramesPerSecond
            }
        }
        .onDisappear { if runner.isRunning { stop() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active && runner.isRunning { stop() } }
        .sheet(item: $sharing) { ShareActivity(items: $0.urls) }
        .alert("Export failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func stop() {
        runner.cancel()
        cancelled = true
    }

    private func metric(_ name: String, value: Double, suffix: String) -> some View {
        HStack {
            Text(name).font(.subheadline).foregroundStyle(HUD.subdued)
            Spacer()
            Text("\(value, specifier: "%.3f") \(suffix)").font(.subheadline.monospaced())
        }
    }
}
