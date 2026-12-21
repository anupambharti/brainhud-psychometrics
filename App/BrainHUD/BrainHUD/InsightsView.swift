import SwiftUI
import Charts
import BrainHUDCore

struct InsightsView: View {
    let store: ResearchStore
    let sleep: SleepMonitor
    @AppStorage("sleepEnabled") private var sleepEnabled = false
    @State private var overlaySleep = true

    private var start: Date {
        Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: Date())) ?? Date()
    }

    private var recent: [SavedSession] {
        store.records.filter { $0.session.date >= start && $0.session.task != .workingMemory }
    }

    private var scores: [SavedSession] { recent.filter { $0.battery != nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Last 7 days").font(.subheadline).foregroundStyle(HUD.subdued)
                HUDCard {
                    Text("Mental Battery").font(.title3.bold())
                    if let last = scores.last?.battery {
                        Text("\(Int(last.rounded())) / 100").font(.system(size: 36, design: .monospaced)).foregroundStyle(HUD.tint(last))
                    }
                    if scores.isEmpty {
                        Text("Complete a reaction task to see your history.").foregroundStyle(HUD.subdued).padding(.vertical)
                    } else {
                        Chart {
                            ForEach(scores) { record in
                                if let battery = record.battery {
                                    LineMark(x: .value("Date", record.session.date), y: .value("Battery", battery), series: .value("Series", "Battery"))
                                        .foregroundStyle(HUD.cyan).symbol(.circle)
                                }
                            }
                            if sleepEnabled && overlaySleep {
                                ForEach(sleep.points) { point in
                                    LineMark(x: .value("Date", point.date), y: .value("Sleep", point.hours * 10), series: .value("Series", "Sleep"))
                                        .foregroundStyle(HUD.amber).lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                                        .symbol(.diamond)
                                }
                            }
                        }
                        .chartYScale(domain: 0...max(100, sleepEnabled && overlaySleep ? (sleep.points.map(\.hours).max() ?? 0) * 10 : 100))
                        .chartXScale(domain: start...Date())
                        .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
                        .chartYAxis {
                            AxisMarks(position: .leading)
                            if sleepEnabled && overlaySleep {
                                AxisMarks(position: .trailing) { value in
                                    if let n = value.as(Double.self) { AxisValueLabel { Text("\(n / 10, specifier: "%.0f")h").foregroundStyle(HUD.amber) } }
                                }
                            }
                        }
                        .frame(height: 200)
                    }
                    if sleepEnabled {
                        Toggle("Sleep overlay", isOn: $overlaySleep)
                        if let message = sleep.message { Text(message).font(.footnote).foregroundStyle(HUD.subdued) }
                    }
                }
                HUDCard {
                    Text("Reaction time").font(.title3.bold())
                    let metrics = recent.compactMap { record -> ReactionPoint? in
                        guard let metrics = SessionMetrics(session: record.session, fitDistribution: false) else { return nil }
                        return ReactionPoint(id: record.id, date: record.session.date, milliseconds: metrics.meanRT)
                    }
                    if metrics.isEmpty {
                        Text("Valid reaction sessions will appear here.").foregroundStyle(HUD.subdued).padding(.vertical)
                    } else {
                        if let last = metrics.last {
                            Text("\(last.milliseconds, specifier: "%.0f") ms").font(.system(size: 36, design: .monospaced))
                        }
                        Chart(metrics) { point in
                            LineMark(x: .value("Date", point.date), y: .value("Mean RT (ms)", point.milliseconds))
                                .foregroundStyle(HUD.cyan).symbol(.circle)
                        }
                        .chartXScale(domain: start...Date())
                        .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisGridLine(); AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
                        .frame(height: 200)
                    }
                    Text("Session mean reaction time, valid trials only.").font(.caption).foregroundStyle(HUD.subdued)
                }
                HUDCard {
                    Text("Session history").font(.headline)
                    if store.records.isEmpty { Text("No saved sessions yet.").foregroundStyle(HUD.subdued) }
                    ForEach(store.records.reversed()) { record in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(record.session.task == .workingMemory ? "2-back memory" : record.session.task == .calibration ? "Calibration" : "Reaction task")
                                    .font(.subheadline.weight(.medium))
                                Text(record.session.date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(HUD.subdued)
                            }
                            Spacer()
                            if let score = record.battery {
                                Text("\(Int(score.rounded()))").font(.headline.monospaced()).foregroundStyle(HUD.tint(score))
                            } else {
                                Text(record.session.interrupted ? "Interrupted" : "Unscored").font(.caption).foregroundStyle(HUD.subdued)
                            }
                        }
                        if record.id != store.records.first?.id { Divider() }
                    }
                }
            }
            .padding(22)
        }
        .hudBackground()
        .navigationTitle("Insights")
        .task(id: sleepEnabled) { if sleepEnabled { await sleep.refresh() } }
    }
}

private struct ReactionPoint: Identifiable {
    let id: UUID
    let date: Date
    let milliseconds: Double
}
