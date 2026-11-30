import Foundation

/// Stores only a shell ID and the saved pairing it belongs to. Terminal output is never written here.
struct MacTerminalSessionStore {
    struct Pairing: Codable, Equatable {
        let macID: String
        let fingerprint: String
        let pairedAt: Date
    }

    private struct Record: Codable {
        let pairing: Pairing
        let session: UUID
    }

    private let directory: URL?

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("TerminalSessions", isDirectory: true)) {
        self.directory = directory
    }

    private var file: URL? { directory?.appendingPathComponent("sessions.json") }

    func session(for pairing: Pairing) throws -> UUID? {
        let record = try read()[pairing.macID]
        return record?.pairing == pairing ? record?.session : nil
    }

    func save(_ session: UUID, for pairing: Pairing) throws {
        var records = try read()
        records[pairing.macID] = Record(pairing: pairing, session: session)
        try write(records)
    }

    @discardableResult
    func remove(_ session: UUID, for pairing: Pairing) throws -> Bool {
        var records = try read()
        guard let record = records[pairing.macID], record.pairing == pairing, record.session == session else { return false }
        records[pairing.macID] = nil
        try write(records)
        return true
    }

    func prune(keeping pairings: [Pairing]) throws {
        let records = try read()
        let kept = records.filter { pairings.contains($0.value.pairing) }
        if kept.count != records.count { try write(kept) }
    }

    private func read() throws -> [String: Record] {
        guard let file else { throw CocoaError(.fileReadNoSuchFile) }
        do {
            return try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
    }

    private func write(_ records: [String: Record]) throws {
        guard var directory, let file else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try directory.setResourceValues(properties)
        try JSONEncoder().encode(records).write(to: file, options: [.atomic, .completeFileProtection])
    }
}
