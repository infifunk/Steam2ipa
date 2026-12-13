import Foundation

struct Steam2ipaExportRecord: Codable, Identifiable {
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

enum Steam2ipaExportHistory {
    private static let key = "steam2ipa.export.history.v1"

    static func load() -> [Steam2ipaExportRecord] {
        guard let data = UserDefaults.standard.data(forKey: key), data.count <= 64 * 1024,
              let records = try? JSONDecoder().decode([Steam2ipaExportRecord].self, from: data) else { return [] }
        return records
    }

    static func append(_ record: Steam2ipaExportRecord) {
        var records = load()
        records.append(record)
        if records.count > 50 { records.removeFirst(records.count - 50) }
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
