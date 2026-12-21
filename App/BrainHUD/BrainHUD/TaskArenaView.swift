import SwiftUI
import UIKit
import BrainHUDCore

/// The UIKit callback captures monotonic time as soon as the finger goes down.
private struct TouchSurface: UIViewRepresentable {
    let label: String
    let action: (Double) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = true
        view.accessibilityTraits = .button
        view.isMultipleTouchEnabled = false
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.action = action
        view.accessibilityLabel = label
    }

    final class TouchView: UIView {
        var action: ((Double) -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            action?(TimingEngine.now())
        }

        override func accessibilityActivate() -> Bool {
            action?(TimingEngine.now())
            return true
        }
    }
}

struct TaskArenaView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: TaskArenaModel
    let onClose: (Bool) -> Void

    init(configuration: TaskConfiguration, store: ResearchStore, onClose: @escaping (Bool) -> Void = { _ in }) {
        self.onClose = onClose
        _model = State(initialValue: TaskArenaModel(configuration: configuration, store: store))
    }

    var body: some View {
        VStack(spacing: 24) {
            HStack {
                Button {
                    if model.phase == .ready || (model.phase == .finished && model.saveError == nil) { close() }
                    else { model.interrupt() }
                } label: {
                    Image(systemName: "xmark").font(.headline).padding(12)
                        .background(HUD.surface, in: Circle())
                }
                .accessibilityLabel("End task")
                Spacer()
                Text(model.configuration.title).font(.headline)
                Spacer()
                Text("\(model.remaining)s").font(.system(.headline, design: .monospaced))
                    .foregroundStyle(HUD.cyan)
            }
            if model.phase == .ready {
                ready
            } else if model.phase == .finished {
                summary
            } else if model.phase == .finishing {
                Spacer()
                ProgressView("Saving session")
                Spacer()
            } else {
                running
            }
        }
        .padding(24)
        .hudBackground()
        .interactiveDismissDisabled(model.phase != .ready && model.phase != .finished)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.interrupt() }
        }
        .onDisappear { model.interrupt() }
    }

    private var ready: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: model.configuration.kind == .workingMemory ? "square.stack.3d.up" : "scope")
                .font(.system(size: 68, weight: .ultraLight)).foregroundStyle(HUD.cyan)
            Text(model.configuration.title).font(.largeTitle.bold())
            Text(model.configuration.kind == .workingMemory
                 ? "Remember each letter. After the first two, choose whether the current letter matches the letter two positions back."
                 : "Wait for the cyan signal, then touch the screen as quickly as you comfortably can. Keep your finger off the screen between signals.")
                .multilineTextAlignment(.center).foregroundStyle(HUD.subdued)
            Text("\(Int(model.configuration.duration)) seconds • Stay in the task until it ends")
                .font(.footnote).foregroundStyle(HUD.subdued)
            Spacer()
            Button("Begin task") {
                if let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive })?.screen {
                    model.start(screen: screen)
                }
            }.buttonStyle(PrimaryButton())
        }
    }

    private var running: some View {
        VStack(spacing: 20) {
            ProgressView(value: Double(model.remaining), total: model.configuration.duration).tint(HUD.cyan)
            Text("TRIALS  \(model.completedTrials)").font(.caption.monospaced()).foregroundStyle(HUD.subdued)
            Spacer()
            if model.configuration.kind == .workingMemory {
                RoundedRectangle(cornerRadius: 24)
                    .fill(HUD.surface)
                    .overlay {
                        Text(model.phase == .stimulus ? model.letter : "·")
                            .font(.system(size: 100, weight: .semibold, design: .monospaced))
                            .foregroundStyle(model.phase == .stimulus ? HUD.cyan : HUD.subdued)
                    }
                    .frame(height: 220)
                HStack {
                    memoryButton("No match", answer: false)
                    memoryButton("Match", answer: true)
                }
                Text(model.completedTrials == 0 ? "Remember the first two letters." : model.feedback)
                    .foregroundStyle(HUD.subdued)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 28).fill(HUD.surface.opacity(0.45))
                    Circle()
                        .fill(model.phase == .stimulus ? HUD.cyan : HUD.surface)
                        .frame(width: 148, height: 148)
                        .shadow(color: model.phase == .stimulus ? HUD.cyan.opacity(0.7) : .clear, radius: 25)
                    TouchSurface(label: model.phase == .stimulus ? "React to signal" : "Wait for signal") {
                        model.touch(at: $0)
                    }
                }
                .frame(maxHeight: 420)
                Text(model.phase == .stimulus ? "TAP NOW" : "WAIT FOR SIGNAL")
                    .font(.headline.monospaced()).foregroundStyle(model.phase == .stimulus ? HUD.cyan : HUD.subdued)
            }
            Spacer()
        }
    }

    private func memoryButton(_ title: String, answer: Bool) -> some View {
        Text(title)
            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 22)
            .background(HUD.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay { TouchSurface(label: title) { model.touch(at: $0, answer: answer) } }
    }

    private var summary: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "checkmark.circle").font(.system(size: 64, weight: .light)).foregroundStyle(HUD.cyan)
            Text(model.result?.interrupted == true ? "Session interrupted" : "Session complete").font(.largeTitle.bold())
            if let session = model.result {
                let valid = SanitizationFilter.completionFraction(session)
                HUDCard {
                    Text("Valid trials").foregroundStyle(HUD.subdued)
                    Text(valid, format: .percent.precision(.fractionLength(0))).font(.system(size: 40, design: .monospaced))
                    Text("\(session.refreshRateHz) Hz display mode").font(.footnote).foregroundStyle(HUD.subdued)
                    if let metrics = SessionMetrics(session: session, fitDistribution: false) {
                        Text("Mean reaction time  \(metrics.meanRT, specifier: "%.0f") ms")
                        if let score = model.saved?.battery {
                            Text("Mental Battery  \(score, specifier: "%.0f") / 100")
                        }
                    }
                    if session.task == .workingMemory {
                        let scored = session.trials.compactMap(\.correct)
                        if !scored.isEmpty {
                            Text("Accuracy  \(Double(scored.filter { $0 }.count) / Double(scored.count), format: .percent)")
                        }
                    }
                    if !SanitizationFilter.isEligible(session) {
                        Text(session.interrupted ? "Interrupted sessions retain their raw trials and are excluded from scoring." : "At least 80% valid trials are needed for a scored session. Raw trials were retained.")
                            .font(.footnote).foregroundStyle(HUD.amber)
                    }
                }
            }
            if let saveError = model.saveError {
                Text(saveError).foregroundStyle(HUD.coral)
                Button("Retry save", action: model.save).buttonStyle(.bordered)
            }
            Spacer()
            Button("Return", action: close).buttonStyle(PrimaryButton()).disabled(model.saveError != nil)
        }
    }

    private func close() {
        let valid = model.saved.map { SanitizationFilter.isEligible($0.session) && !$0.session.interrupted } ?? false
        dismiss()
        onClose(valid)
    }
}
