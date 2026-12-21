import Foundation
import SwiftData
import Observation
import BrainHUDCore

@Model
final class SessionRecord {
    @Attribute(.unique) var id: UUID
    var date: Date
    var payload: Data
    var battery: Double?

    init(session: Session, battery: Double?) throws {
        id = session.id
        date = session.date
        payload = try JSONEncoder().encode(session)
        self.battery = battery
    }
}

struct SavedSession: Identifiable {
    let session: Session
    let battery: Double?
    var id: UUID { session.id }
}

@MainActor @Observable
final class ResearchStore {
    private let container: ModelContainer
    private let defaults = UserDefaults.standard
    private let directory: URL
    private(set) var participantID: UUID
    private(set) var records: [SavedSession] = []

    init() throws {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        directory = root.appendingPathComponent("BrainHUD", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("Sessions.store"))
        container = try ModelContainer(for: SessionRecord.self, configurations: configuration)
        let identifier = defaults.string(forKey: "participantID").flatMap(UUID.init(uuidString:)) ?? UUID()
        participantID = identifier
        defaults.set(identifier.uuidString, forKey: "participantID")
        try protectStoreFiles()
        try reload()
    }

    func reload() throws {
        let stored = try container.mainContext.fetch(FetchDescriptor<SessionRecord>(sortBy: [SortDescriptor(\.date)]))
        records = try stored.map {
            SavedSession(session: try JSONDecoder().decode(Session.self, from: $0.payload), battery: $0.battery)
        }
    }

    @discardableResult
    func save(_ session: Session) throws -> SavedSession {
        if let existing = records.first(where: { $0.id == session.id }) {
            try protectStoreFiles()
            return existing
        }
        var battery: Double?
        if session.task != .workingMemory, let metrics = SessionMetrics(session: session, fitDistribution: false) {
            if let baseline = AnalyticsEngine.rollingBaseline(sessions: records.map(\.session), asOf: session.date,
                                                              participantID: session.participantID) {
                battery = AnalyticsEngine.mentalBattery(metrics: metrics, baseline: baseline)
            } else {
                battery = 80
            }
        }
        let record = try SessionRecord(session: session, battery: battery)
        container.mainContext.insert(record)
        do {
            try container.mainContext.save()
        } catch {
            container.mainContext.rollback()
            throw error
        }
        let saved = SavedSession(session: session, battery: battery)
        records.append(saved)
        records.sort { $0.session.date < $1.session.date }
        // The directory already applies complete file protection to newly created store files.
        try protectStoreFiles()
        return saved
    }

    func deleteAll() throws {
        do {
            try container.mainContext.delete(model: SessionRecord.self)
            try container.mainContext.save()
        } catch {
            container.mainContext.rollback()
            throw error
        }
        records = []
        LocalExport.removeTemporaryCopies()
        participantID = UUID()
        defaults.set(participantID.uuidString, forKey: "participantID")
    }

    private func protectStoreFiles() throws {
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        }
    }
}

enum LocalExport {
    private static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BrainHUDExports", isDirectory: true)
    }

    static func removeTemporaryCopies() {
        try? FileManager.default.removeItem(at: root)
    }

    static func remove(_ files: [URL]) {
        guard let folder = files.first?.deletingLastPathComponent(),
              folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    static func write(_ files: [String: Data]) throws -> [URL] {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        return try files.sorted { $0.key < $1.key }.map { name, bytes in
            let url = directory.appendingPathComponent(name)
            try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        }
    }
}
