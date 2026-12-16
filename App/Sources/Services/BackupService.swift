import Foundation

/// Local backups and restore (spec §59 "Sync & Backup"). iCloud sync needs the paid Apple Developer Program,
/// so for now ABBO keeps automatic daily backups in its own folder and can export or restore a file.
@MainActor
enum BackupService {
    struct BackupFile: Codable {
        var format = "abbo-backup-1"
        var createdAt: Date
        var rows: [BackupRow]
    }

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "ABBO/Backups", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func data(from store: SwiftDataCalendarStore) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(BackupFile(createdAt: Date(), rows: store.exportAll()))
    }

    static func restore(_ data: Data, into store: SwiftDataCalendarStore) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(BackupFile.self, from: data)
        guard file.format == "abbo-backup-1" else { throw CocoaError(.fileReadCorruptFile) }
        try store.replaceAll(with: file.rows)
    }

    /// Writes today's automatic backup if missing and keeps the last 14.
    static func automaticBackup(store: SwiftDataCalendarStore) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let file = folder.appending(path: "ABBO-\(formatter.string(from: Date())).abbobackup")
        guard !FileManager.default.fileExists(atPath: file.path), let data = try? data(from: store) else { return }
        try? data.write(to: file, options: .atomic)
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "abbobackup" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in all.dropFirst(14) { try? FileManager.default.removeItem(at: old) }
    }

    static var latestAutomaticBackup: Date? {
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "abbobackup" }
        return all.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }
}
