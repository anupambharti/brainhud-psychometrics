import Foundation

public enum TrialStatus: String, Codable, Sendable {
    case valid, anticipatory, timeout, structuralMissing
}

public enum TaskKind: String, Codable, Sendable {
    case calibration, vigilance, workingMemory
}

public struct Trial: Codable, Identifiable, Sendable {
    public let id: UUID
    public let index: Int
    public let onset: Double?
    public let response: Double?
    public let reactionTimeMS: Double?
    public let status: TrialStatus
    public let correct: Bool?

    public init(index: Int, onset: Double?, response: Double?, status: TrialStatus, correct: Bool? = nil,
                id: UUID = UUID()) {
        self.id = id
        self.index = index
        self.onset = onset
        self.response = response
        self.reactionTimeMS = onset.flatMap { start in response.map { ($0 - start) * 1000 } }
        self.status = status
        self.correct = correct
    }
}

public struct Session: Codable, Identifiable, Sendable {
    public let id: UUID
    public let participantID: UUID
    public let date: Date
    public let task: TaskKind
    public let refreshRateHz: Int
    public let plannedTrials: Int
    public let interrupted: Bool
    public let trials: [Trial]

    public init(id: UUID = UUID(), participantID: UUID, date: Date = Date(), task: TaskKind,
                refreshRateHz: Int, plannedTrials: Int, interrupted: Bool, trials: [Trial]) {
        self.id = id
        self.participantID = participantID
        self.date = date
        self.task = task
        self.refreshRateHz = refreshRateHz
        self.plannedTrials = plannedTrials
        self.interrupted = interrupted
        self.trials = trials
    }
}

public enum SanitizationFilter {
    public static let minimumRT = 150.0
    public static let maximumRT = 2000.0
    public static let completionThreshold = 0.80

    public static func classify(reactionTimeMS: Double?) -> TrialStatus {
        guard let rt = reactionTimeMS else { return .timeout }
        guard rt.isFinite else { return .structuralMissing }
        if rt < minimumRT { return .anticipatory }
        if rt > maximumRT { return .timeout }
        return .valid
    }

    public static func trial(index: Int, onset: Double, response: Double?, correct: Bool? = nil) -> Trial {
        let rt = response.map { ($0 - onset) * 1000 }
        return Trial(index: index, onset: onset, response: response, status: classify(reactionTimeMS: rt), correct: correct)
    }

    public static func validReactionTimes(_ trials: [Trial]) -> [Double] {
        trials.compactMap { trial in
            guard trial.status == .valid, classify(reactionTimeMS: trial.reactionTimeMS) == .valid else { return nil }
            return trial.reactionTimeMS
        }
    }

    public static func completionFraction(_ session: Session) -> Double {
        guard session.plannedTrials > 0 else { return 0 }
        return min(1, Double(validReactionTimes(session.trials).count) / Double(session.plannedTrials))
    }

    public static func isEligible(_ session: Session) -> Bool {
        !session.interrupted && completionFraction(session) >= completionThreshold
    }
}

public struct SessionMetrics: Codable, Sendable {
    public let meanRT: Double
    public let standardDeviation: Double
    public let coefficientOfVariation: Double
    public let timeoutFraction: Double
    public let validFraction: Double
    public let exGaussian: ExGaussianParameters?

    public init?(session: Session, fitDistribution: Bool = true) {
        guard SanitizationFilter.isEligible(session) else { return nil }
        let times = SanitizationFilter.validReactionTimes(session.trials)
        guard let mean = AnalyticsEngine.mean(times), mean > 0 else { return nil }
        let sd = AnalyticsEngine.standardDeviation(times) ?? 0
        self.meanRT = mean
        self.standardDeviation = sd
        self.coefficientOfVariation = sd / mean
        self.timeoutFraction = Double(session.trials.filter { $0.status == .timeout }.count) / Double(session.plannedTrials)
        self.validFraction = SanitizationFilter.completionFraction(session)
        self.exGaussian = fitDistribution ? ExGaussianMLE.fit(times) : nil
    }
}

public struct Baseline: Sendable {
    public let meanRT: Double
    public let rtSD: Double
    public let meanCV: Double
    public let cvSD: Double
    public let meanTimeoutFraction: Double
    public let timeoutSD: Double
    public let sessionCount: Int
}

public enum AnalyticsEngine {
    public static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty, values.allSatisfy(\.isFinite) else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Population SD, used consistently for descriptive session and baseline statistics.
    public static func standardDeviation(_ values: [Double]) -> Double? {
        guard let average = mean(values) else { return nil }
        return sqrt(values.reduce(0) { $0 + pow($1 - average, 2) } / Double(values.count))
    }

    public static func zScore(_ value: Double, mean: Double, sd: Double) -> Double? {
        guard value.isFinite, mean.isFinite, sd.isFinite, sd > 0 else { return nil }
        return (value - mean) / sd
    }

    /// The preceding seven 24-hour periods, excluding the session being scored and future observations.
    public static func rollingBaseline(sessions: [Session], asOf date: Date, participantID: UUID) -> Baseline? {
        let start = date.addingTimeInterval(-7 * 24 * 60 * 60)
        let metrics = sessions.filter {
            $0.participantID == participantID && $0.date >= start && $0.date < date && $0.task != .workingMemory
        }.compactMap { SessionMetrics(session: $0, fitDistribution: false) }
        guard let rt = mean(metrics.map(\.meanRT)),
              let cv = mean(metrics.map(\.coefficientOfVariation)),
              let timeout = mean(metrics.map(\.timeoutFraction)) else { return nil }
        return Baseline(meanRT: rt, rtSD: standardDeviation(metrics.map(\.meanRT)) ?? 0,
                        meanCV: cv, cvSD: standardDeviation(metrics.map(\.coefficientOfVariation)) ?? 0,
                        meanTimeoutFraction: timeout, timeoutSD: standardDeviation(metrics.map(\.timeoutFraction)) ?? 0,
                        sessionCount: metrics.count)
    }

    /// Experimental composite. Higher reaction time, variability and timeout rate lower the score.
    /// Positive dispersion floors keep a one-session calibration or zero-variance baseline usable.
    public static func mentalBattery(metrics: SessionMetrics, baseline: Baseline) -> Double {
        let rt = zScore(metrics.meanRT, mean: baseline.meanRT, sd: max(20, baseline.rtSD)) ?? 0
        let cv = zScore(metrics.coefficientOfVariation, mean: baseline.meanCV, sd: max(0.05, baseline.cvSD)) ?? 0
        let lapse = zScore(metrics.timeoutFraction, mean: baseline.meanTimeoutFraction, sd: max(0.05, baseline.timeoutSD)) ?? 0
        return min(100, max(0, 80 - 15 * (0.40 * rt + 0.40 * cv + 0.20 * lapse)))
    }
}
