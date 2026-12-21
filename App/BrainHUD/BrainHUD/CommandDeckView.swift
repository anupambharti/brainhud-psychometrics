import SwiftUI
import BrainHUDCore

enum BatteryTier: String, Sendable {
    case ready = "Ready", caution = "Caution", recovery = "Recovery", uncalibrated = "Uncalibrated"

    init(score: Double?) {
        guard let score else { self = .uncalibrated; return }
        if score >= 80 { self = .ready }
        else if score >= 50 { self = .caution }
        else { self = .recovery }
    }
}

/// Step 2B may implement this interface with a proxy. No raw measurements enter the briefing interface.
protocol AuraBriefingProvider {
    func briefing(tier: BatteryTier, streak: Int, sector: Int) -> String
}

struct OfflineAura: AuraBriefingProvider {
    func briefing(tier: BatteryTier, streak: Int, sector: Int) -> String {
        switch tier {
        case .ready: "Systems nominal. Your latest measurements are near your personal reference."
        case .caution: "Telemetry is shifting. Consider a brief pause, then check your next session."
        case .recovery: "Reduced reserves on the latest reading. Take time to recharge."
        case .uncalibrated: "Awaiting telemetry. Complete a reaction task to establish your baseline."
        }
    }
}

struct BatteryGauge: View {
    let score: Double?

    var body: some View {
        let tint = score.map(HUD.tint) ?? HUD.subdued
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) * 0.43
                let start = -225.0
                let sweep = 270.0
                for tick in 0...60 {
                    let degrees = start + sweep * Double(tick) / 60
                    let a = degrees * .pi / 180
                    let inner = radius - (tick % 10 == 0 ? 11 : 5)
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + cos(a) * inner, y: center.y + sin(a) * inner))
                    path.addLine(to: CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius))
                    context.stroke(path, with: .color(HUD.subdued.opacity(0.35)), lineWidth: tick % 10 == 0 ? 2 : 1)
                }
                var track = Path()
                track.addArc(center: center, radius: radius - 22, startAngle: .degrees(start),
                             endAngle: .degrees(start + sweep), clockwise: false)
                context.stroke(track, with: .color(HUD.surface), style: StrokeStyle(lineWidth: 17, lineCap: .round))
                if let score, score > 0 {
                    var filled = Path()
                    filled.addArc(center: center, radius: radius - 22, startAngle: .degrees(start),
                                  endAngle: .degrees(start + sweep * score / 100), clockwise: false)
                    context.stroke(filled, with: .color(tint.opacity(0.15)), style: StrokeStyle(lineWidth: 28, lineCap: .round))
                    context.stroke(filled, with: .color(tint), style: StrokeStyle(lineWidth: 13, lineCap: .round))
                }
            }
            .shadow(color: tint.opacity(0.3), radius: 12)
            VStack(spacing: 5) {
                Text("MENTAL BATTERY").font(.caption.weight(.semibold)).tracking(2).foregroundStyle(HUD.subdued)
                Text(score.map { String(Int($0.rounded())) } ?? "—")
                    .font(.system(size: 76, weight: .light, design: .monospaced)).contentTransition(.numericText())
                Text(BatteryTier(score: score).rawValue.uppercased())
                    .font(.caption.weight(.semibold)).tracking(2).foregroundStyle(tint)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mental Battery")
        .accessibilityValue(score.map { "\(Int($0.rounded())) out of 100, \(BatteryTier(score: $0).rawValue)" } ?? "Uncalibrated")
    }
}

struct CommandDeckView: View {
    let store: ResearchStore
    private let aura: any AuraBriefingProvider = OfflineAura()
    @State private var task: TaskConfiguration?
    @State private var duration = 45.0

    private var score: Double? { store.records.reversed().compactMap(\.battery).first }
    private var taskDays: Set<Date> {
        Set(store.records.filter { $0.battery != nil && !$0.session.interrupted }
            .map { Calendar.current.startOfDay(for: $0.session.date) })
    }
    private var streak: Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: Date())
        if !taskDays.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while taskDays.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
    private var sector: Int { taskDays.count / 7 + 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("COMMAND DECK", systemImage: "scope").font(.caption.weight(.semibold))
                        .tracking(1.5).foregroundStyle(HUD.cyan)
                    Spacer()
                    Text(Date.now, format: .dateTime.month(.abbreviated).day()).font(.caption.monospaced())
                        .foregroundStyle(HUD.subdued)
                }
                BatteryGauge(score: score)
                    .frame(maxWidth: 254).frame(maxWidth: .infinity)
                    .padding(.vertical, -8)
                HUDCard {
                    HStack {
                        Image(systemName: "waveform.path").foregroundStyle(HUD.cyan)
                        Text("AURA briefing").font(.headline)
                        Spacer()
                        Text("LOCAL").font(.caption.monospaced()).foregroundStyle(HUD.subdued)
                    }
                    Text(aura.briefing(tier: BatteryTier(score: score), streak: streak, sector: sector))
                        .font(.subheadline).foregroundStyle(HUD.subdued)
                }
                HUDCard {
                    HStack {
                        Label("Sector \(sector)", systemImage: "safari").font(.headline)
                        Spacer()
                        Label("\(streak) day streak", systemImage: "flame").font(.subheadline).foregroundStyle(HUD.amber)
                    }
                    ProgressView(value: Double(taskDays.count % 7), total: 7).tint(HUD.cyan)
                    Text("\(taskDays.count % 7) of 7 active days to next sector").font(.caption).foregroundStyle(HUD.subdued)
                }
                VStack(spacing: 12) {
                    HStack {
                        Text("Reaction task").font(.headline)
                        Spacer()
                        Text("\(Int(duration))s").font(.subheadline.monospaced()).foregroundStyle(HUD.cyan)
                    }
                    Slider(value: $duration, in: 30...90, step: 15).accessibilityLabel("Task duration")
                    Button {
                        task = TaskConfiguration(kind: .vigilance, duration: duration, pacingScore: score)
                    } label: { Label("Start reaction task", systemImage: "bolt.fill") }
                    .buttonStyle(PrimaryButton())
                    Button {
                        task = TaskConfiguration(kind: .workingMemory, duration: 40, pacingScore: nil)
                    } label: {
                        Label("2-back memory", systemImage: "square.stack.3d.up")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                            .background(HUD.surface, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            .padding(22)
            .padding(.bottom, 24)
        }
        .hudBackground()
        .navigationTitle("BrainHUD")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $task) { configuration in
            TaskArenaView(configuration: configuration, store: store)
        }
    }
}
