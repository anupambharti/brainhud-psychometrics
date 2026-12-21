import SwiftUI
import BrainHUDCore

struct OnboardingFlowView: View {
    let store: ResearchStore
    let sleep: SleepMonitor
    let finish: () -> Void
    @AppStorage("sleepEnabled") private var sleepEnabled = false
    @State private var page = 0
    @State private var accepted = false
    @State private var calibration: TaskConfiguration?
    @State private var sleepSheet = false
    @State private var healthRequest = false
    @State private var calibrationFailed = false
    @State private var calibrationPassed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Image(systemName: "scope").font(.title2).foregroundStyle(HUD.cyan)
                Text("BrainHUD").font(.title2.bold())
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<3) { index in
                        Capsule().fill(index <= page ? HUD.cyan : HUD.surface).frame(width: 22, height: 4)
                    }
                }
                .accessibilityLabel("Step \(page + 1) of 3")
            }
            Spacer()
            switch page {
            case 0:
                intro
            case 1:
                disclaimer
            default:
                calibrationPage
            }
            Spacer()
            if page < 2 {
                Button(page == 0 ? "Continue" : "Continue to calibration") {
                    withAnimation(.easeInOut) { page += 1 }
                }
                .buttonStyle(PrimaryButton())
                .disabled(page == 1 && !accepted)
            } else {
                Button("Start 45-second calibration") {
                    calibration = TaskConfiguration(kind: .calibration, duration: 45, pacingScore: nil)
                }.buttonStyle(PrimaryButton())
            }
            if page > 0 {
                Button("Back") { page -= 1 }
                    .font(.footnote).frame(maxWidth: .infinity).foregroundStyle(HUD.subdued)
            }
        }
        .padding(26)
        .hudBackground()
        .fullScreenCover(item: $calibration, onDismiss: {
            if calibrationPassed { sleepSheet = true }
        }) { config in
            TaskArenaView(configuration: config, store: store) { valid in
                calibration = nil
                calibrationPassed = valid
                calibrationFailed = !valid
            }
        }
        .sheet(isPresented: $sleepSheet, onDismiss: finish) {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "moon.stars").font(.system(size: 50, weight: .light)).foregroundStyle(HUD.cyan)
                Text("Add sleep context?").font(.largeTitle.bold())
                Text("BrainHUD can optionally read sleep duration from Apple Health and display it beside your task trends. The reaction and memory tasks work without it.")
                    .foregroundStyle(HUD.subdued)
                Spacer()
                if let message = sleep.message { Text(message).font(.footnote).foregroundStyle(HUD.amber) }
                Button(healthRequest ? "Connecting…" : "Connect Apple Health") {
                    healthRequest = true
                    Task {
                        sleepEnabled = await sleep.request()
                        healthRequest = false
                        if sleepEnabled { sleepSheet = false }
                    }
                }
                .buttonStyle(PrimaryButton()).disabled(healthRequest || !sleep.available)
                Button("Continue without sleep data") {
                    sleepEnabled = false
                    sleep.clear()
                    sleepSheet = false
                }
                .frame(maxWidth: .infinity).disabled(healthRequest)
            }
            .padding(28)
            .hudBackground()
            .presentationDetents([.medium, .large])
            .interactiveDismissDisabled(healthRequest)
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 22) {
            ZStack {
                Circle().strokeBorder(HUD.surface, lineWidth: 1).frame(width: 200, height: 200)
                Circle().strokeBorder(HUD.cyan.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [4, 9]))
                    .frame(width: 170, height: 170)
                Image(systemName: "brain").font(.system(size: 78, weight: .ultraLight)).foregroundStyle(HUD.cyan)
            }
            .frame(maxWidth: .infinity)
            Text("Check your\nmental battery.").font(.system(size: 42, weight: .bold))
            Text("Short reaction and memory tasks help you track changes in your own performance over time.")
                .font(.title3).foregroundStyle(HUD.subdued)
            Label("On-device measurements", systemImage: "lock.shield")
                .foregroundStyle(HUD.cyan)
        }
    }

    private var disclaimer: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Understand your results").font(.largeTitle.bold())
            HUDCard {
                Image(systemName: "info.circle").font(.title2).foregroundStyle(HUD.amber)
                Text("BrainHUD is not a medical device. It is intended for personal wellness and research. The Mental Battery score is experimental and must not be used to diagnose or treat any health condition.")
                    .font(.body)
                Text("Your results stay on your device unless you choose to export them.").foregroundStyle(HUD.subdued)
            }
            Button {
                accepted.toggle()
            } label: {
                HStack(alignment: .top) {
                    Image(systemName: accepted ? "checkmark.square.fill" : "square").font(.title2)
                    Text("I understand and agree to use BrainHUD for wellness and research.").multilineTextAlignment(.leading)
                }
            }
            .accessibilityAddTraits(accepted ? .isSelected : [])
        }
    }

    private var calibrationPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "target").font(.system(size: 64, weight: .light)).foregroundStyle(HUD.cyan)
            Text("Establish your baseline").font(.largeTitle.bold())
            Text("For 45 seconds, react each time a cyan signal appears. Your initial results provide a personal reference for future sessions.")
                .font(.title3).foregroundStyle(HUD.subdued)
            if calibrationFailed {
                Text("Calibration needs a completed session with at least 80% valid trials. Try again when you can focus.")
                    .foregroundStyle(HUD.amber)
            }
        }
    }
}
