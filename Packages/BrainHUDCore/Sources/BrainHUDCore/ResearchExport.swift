import Foundation

public struct ResearchSession: Codable, Sendable {
    public let id: UUID
    public let participantID: UUID
    public let date: Date
    public let task: TaskKind
    public let refreshRateHz: Int
    public let plannedTrials: Int
    public let interrupted: Bool
    public let eligible: Bool
    public let validFraction: Double
    public let metrics: SessionMetrics?
    public let mentalBattery: Double?

    public init(session: Session, mentalBattery: Double?) {
        id = session.id
        participantID = session.participantID
        date = session.date
        task = session.task
        refreshRateHz = session.refreshRateHz
        plannedTrials = session.plannedTrials
        interrupted = session.interrupted
        eligible = SanitizationFilter.isEligible(session)
        validFraction = SanitizationFilter.completionFraction(session)
        metrics = SessionMetrics(session: session)
        self.mentalBattery = mentalBattery
    }
}

private struct ResearchTrial: Codable {
    let sessionID: UUID
    let participantID: UUID
    let trial: Trial
}

public enum ResearchExport {
    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    public static func files(sessions: [Session], batteryScores: [UUID: Double], json: Bool) throws -> [String: Data] {
        let summaries = sessions.map { ResearchSession(session: $0, mentalBattery: batteryScores[$0.id]) }
        let trials = sessions.flatMap { session in
            session.trials.map { ResearchTrial(sessionID: session.id, participantID: session.participantID, trial: $0) }
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return ["sessions.json": try encoder.encode(summaries), "raw_trials.json": try encoder.encode(trials)]
        }
        let iso = ISO8601DateFormatter()
        var sessionRows = ["session_id,participant_id,date,task,refresh_rate_hz,planned_trials,interrupted,eligible,valid_fraction,mean_rt_ms,sd_rt_ms,cv,timeout_fraction,exgaussian_mu,exgaussian_sigma,exgaussian_tau,mental_battery"]
        for s in summaries {
            let metrics = s.metrics
            let columns = [s.id.uuidString, s.participantID.uuidString, iso.string(from: s.date), s.task.rawValue,
                           String(s.refreshRateHz), String(s.plannedTrials), String(s.interrupted), String(s.eligible),
                           number(s.validFraction), number(metrics?.meanRT), number(metrics?.standardDeviation),
                           number(metrics?.coefficientOfVariation), number(metrics?.timeoutFraction),
                           number(metrics?.exGaussian?.mu), number(metrics?.exGaussian?.sigma),
                           number(metrics?.exGaussian?.tau), number(s.mentalBattery)]
            sessionRows.append(columns.joined(separator: ","))
        }
        var trialRows = ["session_id,participant_id,trial_id,index,onset_s,response_s,rt_ms,status,correct"]
        for row in trials {
            let t = row.trial
            let columns = [row.sessionID.uuidString, row.participantID.uuidString, t.id.uuidString, String(t.index),
                           number(t.onset), number(t.response), number(t.reactionTimeMS), t.status.rawValue,
                           t.correct.map { String($0) } ?? ""]
            trialRows.append(columns.joined(separator: ","))
        }
        return ["sessions.csv": Data((sessionRows.joined(separator: "\n") + "\n").utf8),
                "raw_trials.csv": Data((trialRows.joined(separator: "\n") + "\n").utf8)]
    }
}
