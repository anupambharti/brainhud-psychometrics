import Foundation
import UIKit
import Observation
import CoreHaptics
import BrainHUDCore

struct TaskConfiguration: Identifiable {
    let id = UUID()
    let kind: TaskKind
    let duration: Double
    let pacingScore: Double?

    var title: String {
        switch kind {
        case .calibration: return "Initial calibration"
        case .vigilance: return "Reaction task"
        case .workingMemory: return "2-back memory"
        }
    }
}

@MainActor @Observable
final class TaskArenaModel {
    enum Phase { case ready, waiting, stimulus, finishing, finished }

    let configuration: TaskConfiguration
    private let participantID: UUID
    private let store: ResearchStore
    private let timing = TimingEngine()
    private var clock: DisplayClock?
    private var hapticEngine: CHHapticEngine?
    private var sessionStart = 0.0
    private var sessionDate = Date()
    private var due = 0.0
    private var onset: Double?
    private var capturedTrials: [Task<Trial, Never>] = []
    private var elapsed = 0.0
    private var targetIntervals: [Double] = []
    private var letters: [String] = []
    private var currentMatch: Bool?
    private var warmup = false
    private var selectedRate = 60
    private var slotPending = false
    private var lastRT: Double?

    private(set) var phase: Phase = .ready
    private(set) var remaining: Int
    private(set) var completedTrials = 0
    private(set) var letter = ""
    private(set) var result: Session?
    private(set) var feedback = ""
    private(set) var saved: SavedSession?
    private(set) var saveError: String?

    init(configuration: TaskConfiguration, store: ResearchStore) {
        self.configuration = configuration
        self.participantID = store.participantID
        self.store = store
        self.remaining = Int(configuration.duration)
    }

    func start(screen: UIScreen) {
        guard phase == .ready else { return }
        sessionDate = Date()
        sessionStart = TimingEngine.now()
        let mode = RefreshMode.adaptive(for: screen)
        selectedRate = mode.targetHz
        setupHaptics()
        schedule(after: sessionStart)
        clock = DisplayClock(mode: mode) { [weak self] previous, target, now in
            self?.tick(previous: previous, target: target, now: now)
        }
        clock?.start()
    }

    private func tick(previous: Double, target: Double, now: Double) {
        targetIntervals.append(target - previous)
        elapsed = now - sessionStart
        let seconds = max(0, Int(ceil(configuration.duration - elapsed)))
        if remaining != seconds { remaining = seconds }

        if phase == .stimulus, let onset, now - onset >= 2 {
            completeSlot(response: nil, answer: nil, now: now)
        }
        if elapsed >= configuration.duration {
            finish(interrupted: false)
            return
        }
        if phase == .waiting, slotPending, now >= due {
            // Allow the whole response window or end without scheduling an incomplete slot.
            guard now - sessionStart + 2 <= configuration.duration + 0.05 else {
                slotPending = false
                return
            }
            onset = now
            phase = .stimulus
            if configuration.kind == .workingMemory { nextLetter() }
        }
    }

    func touch(at timestamp: Double, answer: Bool? = nil) {
        switch phase {
        case .waiting where slotPending && configuration.kind != .workingMemory:
            // A press before stimulus onset is recorded explicitly with no invented onset time.
            append(onset: nil, response: timestamp, status: .anticipatory, correct: nil)
            feedback = "Too early"
            schedule(after: timestamp)
        case .stimulus:
            completeSlot(response: timestamp, answer: answer, now: timestamp)
        default:
            break
        }
    }

    private func completeSlot(response: Double?, answer: Bool?, now: Double) {
        guard let onset else { return }
        let rt = response.map { ($0 - onset) * 1000 }
        let status = SanitizationFilter.classify(reactionTimeMS: rt)
        if !warmup {
            let correct = configuration.kind == .workingMemory ? answer.map { $0 == currentMatch } ?? false : nil
            append(onset: onset, response: response, status: status, correct: correct)
        }
        if status == .valid { lastRT = rt }
        if configuration.kind == .workingMemory {
            feedback = warmup ? "Remember the letter" : (answer == currentMatch ? "Correct" : "Incorrect")
        } else {
            feedback = status == .valid ? String(format: "%.0f ms", rt ?? 0) : (status == .timeout ? "Timeout" : "Too early")
        }
        if response != nil { pulse() }
        self.onset = nil
        warmup = false
        schedule(after: now)
    }

    private func schedule(after timestamp: Double) {
        phase = .waiting
        let delay: Double
        if configuration.kind == .workingMemory {
            delay = 1
        } else {
            let slower = (lastRT ?? 0) > 450 || (configuration.pacingScore ?? 80) < 50
            delay = slower ? Double.random(in: 4...10) : Double.random(in: 2...10)
        }
        due = timestamp + delay
        slotPending = due + 2 <= sessionStart + configuration.duration
    }

    private func nextLetter() {
        let alphabet = ["A", "F", "K", "M", "R", "T", "V", "X"]
        warmup = letters.count < 2
        if warmup {
            letter = alphabet.randomElement() ?? "A"
            currentMatch = nil
        } else {
            let target = letters[letters.count - 2]
            let match = Double.random(in: 0...1) < 0.35
            letter = match ? target : (alphabet.filter { $0 != target }.randomElement() ?? "A")
            currentMatch = match
        }
        letters.append(letter)
    }

    private func append(onset: Double?, response: Double?, status: TrialStatus, correct: Bool?) {
        let index = capturedTrials.count
        let engine = timing
        capturedTrials.append(Task {
            await engine.recordTrial(index: index, onset: onset, response: response, status: status, correct: correct)
        })
        completedTrials = capturedTrials.count
    }

    func interrupt() {
        guard phase == .waiting || phase == .stimulus else { return }
        finish(interrupted: true)
    }

    private func finish(interrupted: Bool) {
        guard phase == .waiting || phase == .stimulus else { return }
        if interrupted, slotPending, configuration.kind != .workingMemory || letters.count >= 2 {
            append(onset: onset, response: nil, status: .structuralMissing, correct: nil)
        }
        phase = .finishing
        clock?.stop()
        clock = nil
        hapticEngine?.stop()
        hapticEngine = nil
        let intervals = targetIntervals.filter { $0 > 0 && $0.isFinite }.sorted()
        let median = intervals.isEmpty ? 1.0 / Double(selectedRate) : intervals[intervals.count / 2]
        let activeRate = selectedRate == 120 && median <= 1.0 / 79 ? 120 : 60
        Task {
            var trials: [Trial] = []
            for captured in capturedTrials { trials.append(await captured.value) }
            await timing.setRefreshRate(activeRate)
            let session = Session(participantID: participantID, date: sessionDate, task: configuration.kind,
                                  refreshRateHz: await timing.refreshRateHz, plannedTrials: trials.count,
                                  interrupted: interrupted, trials: trials)
            result = session
            save()
            phase = .finished
        }
    }

    func save() {
        guard let result else { return }
        do {
            saved = try store.save(result)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func setupHaptics() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            try engine.start()
            hapticEngine = engine
        } catch {
            hapticEngine = nil
        }
    }

    private func pulse() {
        guard let hapticEngine else { return }
        let event = CHHapticEvent(eventType: .hapticTransient,
                                  parameters: [.init(parameterID: .hapticIntensity, value: 0.35),
                                               .init(parameterID: .hapticSharpness, value: 0.65)],
                                  relativeTime: 0)
        if let pattern = try? CHHapticPattern(events: [event], parameters: []),
           let player = try? hapticEngine.makePlayer(with: pattern) {
            try? player.start(atTime: 0)
        }
    }
}
