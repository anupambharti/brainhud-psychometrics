import Foundation
import HealthKit
import Observation

struct SleepPoint: Identifiable {
    let date: Date
    let hours: Double
    var id: Date { date }
}

@MainActor @Observable
final class SleepMonitor {
    private let healthStore = HKHealthStore()
    private var generation = 0
    private(set) var points: [SleepPoint] = []
    private(set) var message: String?
    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    func request() async -> Bool {
        guard available, let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            message = "Sleep data is unavailable on this device."
            return false
        }
        do {
            try await healthStore.requestAuthorization(toShare: [], read: [type])
            await refresh()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func clear() {
        generation += 1
        points = []
        message = nil
    }

    func refresh() async {
        guard available, let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return }
        generation += 1
        let requestGeneration = generation
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date(), options: [])
        do {
            let samples: [HKCategorySample] = try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                          sortDescriptors: nil) { _, results, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: results as? [HKCategorySample] ?? []) }
                }
                healthStore.execute(query)
            }
            guard generation == requestGeneration else { return }
            let asleep = samples.filter {
                [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                 HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                 HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                 HKCategoryValueSleepAnalysis.asleepREM.rawValue].contains($0.value)
            }
            // Merge overlapping samples from multiple sources before summing daily duration.
            points = (0...6).compactMap { offset in
                guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                      let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
                let intervals = asleep.compactMap { sample -> DateInterval? in
                    let lower = max(day, sample.startDate)
                    let upper = min(next, sample.endDate)
                    return upper > lower ? DateInterval(start: lower, end: upper) : nil
                }.sorted { $0.start < $1.start }
                var merged: [DateInterval] = []
                for interval in intervals {
                    if let last = merged.last, interval.start <= last.end {
                        merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
                    } else {
                        merged.append(interval)
                    }
                }
                guard !merged.isEmpty else { return nil }
                return SleepPoint(date: day, hours: merged.reduce(0) { $0 + $1.duration } / 3600)
            }
            message = points.isEmpty ? "No sleep samples available. Check Health permissions if you expect data." : nil
        } catch {
            guard generation == requestGeneration else { return }
            points = []
            message = error.localizedDescription
        }
    }
}
