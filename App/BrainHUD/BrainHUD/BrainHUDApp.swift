import SwiftUI

@main
struct BrainHUDApp: App {
    @State private var store: ResearchStore?
    @State private var storageError: String?
    @State private var sleep = SleepMonitor()

    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--auto-benchmark") {
                AutoBenchmarkView()
            } else {
                normalContent
            }
        }
    }

    private var normalContent: some View {
        Group {
            if let store {
                RootView(store: store, sleep: sleep)
            } else if let storageError {
                VStack(spacing: 18) {
                    Image(systemName: "externaldrive.badge.exclamationmark").font(.largeTitle)
                    Text("Research storage unavailable").font(.title2.bold())
                    Text(storageError).foregroundStyle(HUD.subdued).multilineTextAlignment(.center)
                    Button("Retry", action: openStore).buttonStyle(PrimaryButton())
                }.padding(24)
            } else {
                ProgressView("Opening BrainHUD")
            }
        }
        .hudBackground()
        .task { if store == nil { openStore() } }
    }

    private func openStore() {
        do {
            store = try ResearchStore()
            storageError = nil
        } catch {
            storageError = error.localizedDescription
        }
    }
}

struct RootView: View {
    let store: ResearchStore
    let sleep: SleepMonitor
    @AppStorage("onboardingComplete") private var onboardingComplete = false

    var body: some View {
        if onboardingComplete {
            TabView {
                NavigationStack { CommandDeckView(store: store) }
                    .tabItem { Label("Command", systemImage: "gauge.with.dots.needle.67percent") }
                NavigationStack { InsightsView(store: store, sleep: sleep) }
                    .tabItem { Label("Insights", systemImage: "chart.xyaxis.line") }
                NavigationStack { SettingsAndResearchView(store: store, sleep: sleep) }
                    .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .tint(HUD.cyan)
        } else {
            OnboardingFlowView(store: store, sleep: sleep) { onboardingComplete = true }
        }
    }
}
