import Foundation

struct SteamVaultExportRecord: Codable, Identifiable {
    var id: UUID
    let folderName: String
    let fileCount: Int
    let totalBytes: Int64
    let date: Date

    init(id: UUID = UUID(), folderName: String, fileCount: Int, totalBytes: Int64, date: Date) {
        self.id = id
        self.folderName = folderName
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.date = date
    }
}

enum SteamVaultExportHistory {
    private static let key = "steamvault.export.history.v1"

    static func load() -> [SteamVaultExportRecord] {
        guard let data = UserDefaults.standard.data(forKey: key), data.count <= 64 * 1024,
              let records = try? JSONDecoder().decode([SteamVaultExportRecord].self, from: data) else { return [] }
        return records
    }

    static func append(_ record: SteamVaultExportRecord) {
        var records = load()
        records.append(record)
        if records.count > 50 { records.removeFirst(records.count - 50) }
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
