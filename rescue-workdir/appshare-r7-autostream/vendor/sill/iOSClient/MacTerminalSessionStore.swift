import Foundation

/// Stores only a shell ID and the saved pairing it belongs to. Terminal output is never written here.
struct MacTerminalSessionStore {
    struct Pairing: Codable, Equatable {
        let macID: String
        let fingerprint: String
        // SavedMacs writes seconds since 1970. Project onto that representation before
        // comparing, so a fractional Date agrees before and after the saved Mac is decoded.
        private let pairedAtUnix: Double

        init(macID: String, fingerprint: String, pairedAt: Date) {
            self.macID = macID
            self.fingerprint = fingerprint
            pairedAtUnix = Date(timeIntervalSince1970: pairedAt.timeIntervalSince1970).timeIntervalSince1970
        }

        private enum CodingKeys: String, CodingKey { case macID, fingerprint, pairedAtUnix, pairedAt }

        init(from decoder: Decoder) throws {
            let record = try decoder.container(keyedBy: CodingKeys.self)
            let date: Date
            if let seconds = try record.decodeIfPresent(Double.self, forKey: .pairedAtUnix) {
                date = Date(timeIntervalSince1970: seconds)
            } else {
                let seconds = try record.decode(Double.self, forKey: .pairedAt)
                date = Date(timeIntervalSinceReferenceDate: seconds)
            }
            self.init(macID: try record.decode(String.self, forKey: .macID),
                      fingerprint: try record.decode(String.self, forKey: .fingerprint), pairedAt: date)
        }

        func encode(to encoder: Encoder) throws {
            var record = encoder.container(keyedBy: CodingKeys.self)
            try record.encode(macID, forKey: .macID)
            try record.encode(fingerprint, forKey: .fingerprint)
            try record.encode(pairedAtUnix, forKey: .pairedAtUnix)
        }
    }

    private struct Record: Codable {
        let pairing: Pairing
        let session: UUID
        let visibleScene: String?
    }

    private struct DecodedRecord: Decodable {
        let value: Record?
        init(from decoder: Decoder) { value = try? Record(from: decoder) }
    }

    private let directory: URL?

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("TerminalSessions", isDirectory: true)) {
        self.directory = directory
    }

    private var file: URL? { directory?.appendingPathComponent("sessions.json") }

    func session(for pairing: Pairing) throws -> UUID? {
        let record = try read().records[pairing.macID]
        return record?.pairing == pairing ? record?.session : nil
    }

    func visibleSession(for pairing: Pairing, in scene: String) throws -> UUID? {
        let record = try read().records[pairing.macID]
        return record?.pairing == pairing && record?.visibleScene == scene ? record?.session : nil
    }

    func save(_ session: UUID, for pairing: Pairing, visibleScene: String? = nil) throws {
        var records = try read().records
        records[pairing.macID] = Record(pairing: pairing, session: session, visibleScene: visibleScene)
        try write(records)
    }

    func hide(_ session: UUID, for pairing: Pairing, in scene: String) throws {
        var records = try read().records
        guard let record = records[pairing.macID], record.pairing == pairing,
              record.session == session, record.visibleScene == scene else { return }
        records[pairing.macID] = Record(pairing: pairing, session: session, visibleScene: nil)
        try write(records)
    }

    @discardableResult
    func remove(_ session: UUID, for pairing: Pairing) throws -> Bool {
        var records = try read().records
        guard let record = records[pairing.macID], record.pairing == pairing, record.session == session else { return false }
        records[pairing.macID] = nil
        try write(records)
        return true
    }

    func prune(keeping pairings: [Pairing]) throws {
        let (records, malformed) = try read()
        let kept = records.filter { pairings.contains($0.value.pairing) }
        if malformed || kept.count != records.count { try write(kept) }
    }

    private func read() throws -> (records: [String: Record], malformed: Bool) {
        guard let file else { throw CocoaError(.fileReadNoSuchFile) }
        do {
            let decoded = try JSONDecoder().decode([String: DecodedRecord].self, from: Data(contentsOf: file))
            let records = decoded.compactMapValues(\.value).filter { $0.key == $0.value.pairing.macID }
            return (records, records.count != decoded.count)
        } catch CocoaError.fileReadNoSuchFile {
            return ([:], false)
        }
    }

    private func write(_ records: [String: Record]) throws {
        guard var directory, let file else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var properties = URLResourceValues()
        properties.isExcludedFromBackup = true
        try directory.setResourceValues(properties)
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try JSONEncoder().encode(records).write(to: file, options: options)
    }
}
