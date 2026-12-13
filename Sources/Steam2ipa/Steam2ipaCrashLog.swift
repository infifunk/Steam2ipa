import Foundation
import Darwin

/// Records the active export independently of the app lifecycle. iOS does not
/// reliably call applicationWillTerminate, and it does not expose a definitive
/// jetsam reason to an app. A leftover export marker therefore means the
/// export was interrupted; the report deliberately does not claim a cause.
enum Steam2ipaCrashLog {
    private static let markerName = "SV-export-active.json"
    private static let validationMarkerName = "SV-validation-active.json"
    private static let logName = "SVcrash-log.txt"

    private struct ValidationState: Codable {
        var startedAt: Date
        var archive: String
        var stage: String
        var currentFile: String
        var completedFiles: Int
        var totalFiles: Int?
        var peakRSSMB: Int64?
        var lastUpdated: Date
    }

    private struct ExportState: Codable {
        var startedAt: Date
        var sourceFolder: String
        var destination: String
        var totalBytes: Int64
        var totalFiles: Int
        var completedBytes: Int64
        var completedFiles: Int
        var currentFile: String
        var lastUpdated: Date
    }

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private static var marker: URL { documents.appendingPathComponent(markerName) }
    private static var validationMarker: URL { documents.appendingPathComponent(validationMarkerName) }
    static var logURL: URL { documents.appendingPathComponent(logName) }
    static var hasCrashLog: Bool { FileManager.default.fileExists(atPath: logURL.path) }


    /// Clears crash reports and every marker that could recreate one on next launch.
    static func clearAll() {
        try? FileManager.default.removeItem(at: logURL)
        try? FileManager.default.removeItem(at: marker)
        try? FileManager.default.removeItem(at: validationMarker)
    }

    static func beginSession() {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: validationMarker.path),
           let size = attributes[.size] as? NSNumber, size.intValue <= 64 * 1024,
           let data = try? Data(contentsOf: validationMarker),
           let state = try? JSONDecoder().decode(ValidationState.self, from: data) {
            let diagnosticURL = documents.appendingPathComponent("Diagnostics", isDirectory: true)
                .appendingPathComponent("Steam2ipa-log.txt")
            let priorLog = (try? String(contentsOf: diagnosticURL, encoding: .utf8)) ?? "No diagnostic log was persisted."
            let report = [
                "STEAM2IPA INTERRUPTED ZIP VALIDATION",
                "Detected: \(ISO8601DateFormatter().string(from: Date()))",
                "Started: \(ISO8601DateFormatter().string(from: state.startedAt))",
                "Archive: \(state.archive)",
                "Last stage: \(state.stage)",
                "Last file: \(state.currentFile.isEmpty ? "Not recorded" : state.currentFile)",
                "Completed files at checkpoint: \(state.completedFiles)/\(state.totalFiles ?? 0)",
                "Peak resident memory at checkpoint: \(state.peakRSSMB ?? 0) MiB (process high-water mark)",
                "Elapsed before interruption: \(Int(state.lastUpdated.timeIntervalSince(state.startedAt))) seconds",
                "Last checkpoint: \(ISO8601DateFormatter().string(from: state.lastUpdated))",
                "",
                "Termination reason: Unknown. This confirms validation was left unfinished; it does not prove a crash or memory-pressure termination.",
                "",
                "PREVIOUS STEAM2IPA LOG",
                priorLog
            ].joined(separator: "\n")
            try? report.write(to: logURL, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: validationMarker)
        }
        guard FileManager.default.fileExists(atPath: marker.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: marker.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= 64 * 1024,
              let data = try? Data(contentsOf: marker),
              let state = try? JSONDecoder().decode(ExportState.self, from: data) else { return }

        let diagnosticURL = documents.appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("GameExport-log.txt")
        let priorExportLog = (try? String(contentsOf: diagnosticURL, encoding: .utf8)) ?? "No export log was persisted."
        let report = [
            "STEAM2IPA INTERRUPTED EXPORT REPORT",
            "Detected: \(ISO8601DateFormatter().string(from: Date()))",
            "Started: \(ISO8601DateFormatter().string(from: state.startedAt))",
            "Source folder: \(state.sourceFolder)",
            "Destination: \(state.destination)",
            "Progress at last checkpoint: \(state.completedFiles)/\(state.totalFiles) files",
            "Bytes at last checkpoint: \(state.completedBytes) / \(state.totalBytes)",
            "Last file: \(state.currentFile.isEmpty ? "Not recorded" : state.currentFile)",
            "Last checkpoint: \(ISO8601DateFormatter().string(from: state.lastUpdated))",
            "",
            "Termination reason: Unknown. iOS does not provide an app-readable guarantee that distinguishes memory pressure, system termination, force quit, or a crash.",
            "",
            "PREVIOUS GAME EXPORT LOG",
            priorExportLog
        ].joined(separator: "\n")
        try? report.write(to: logURL, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: marker)
    }

    static func beginValidation(archive: URL) {
        let now = Date()
        let state = ValidationState(startedAt: now, archive: archive.lastPathComponent,
            stage: "Starting", currentFile: "", completedFiles: 0, totalFiles: 0,
            peakRSSMB: peakResidentMemoryMB(), lastUpdated: now)
        persistValidation(state)
    }

    static func updateValidation(stage: String, currentFile: String = "",
                                 completedFiles: Int = 0, totalFiles: Int = 0) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: validationMarker.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= 64 * 1024,
              let data = try? Data(contentsOf: validationMarker),
              var state = try? JSONDecoder().decode(ValidationState.self, from: data) else { return }
        state.stage = stage
        state.currentFile = currentFile
        state.completedFiles = completedFiles
        if totalFiles > 0 { state.totalFiles = totalFiles }
        state.peakRSSMB = max(state.peakRSSMB ?? 0, peakResidentMemoryMB())
        state.lastUpdated = Date()
        persistValidation(state)
    }

    /// Darwin reports ru_maxrss in bytes: this is the process lifetime peak,
    /// not a live/current-memory reading.
    private static func peakResidentMemoryMB() -> Int64 {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Int64(usage.ru_maxrss / 1_048_576)
    }

    static func finishValidation() {
        try? FileManager.default.removeItem(at: validationMarker)
    }

    private static func persistValidation(_ state: ValidationState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: validationMarker, options: .atomic)
    }

    static func beginExport(folder: URL, destination: URL, totalBytes: Int64, totalFiles: Int) {
        let now = Date()
        let state = ExportState(startedAt: now, sourceFolder: folder.lastPathComponent,
            destination: destination.lastPathComponent, totalBytes: totalBytes, totalFiles: totalFiles,
            completedBytes: 0, completedFiles: 0, currentFile: "", lastUpdated: now)
        persist(state)
    }

    static func updateExport(currentFile: String, completedBytes: Int64, completedFiles: Int) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: marker.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= 64 * 1024,
              let data = try? Data(contentsOf: marker),
              var state = try? JSONDecoder().decode(ExportState.self, from: data) else { return }
        state.currentFile = currentFile
        state.completedBytes = completedBytes
        state.completedFiles = completedFiles
        state.lastUpdated = Date()
        persist(state)
    }

    static func finishExport() {
        try? FileManager.default.removeItem(at: marker)
    }

    private static func persist(_ state: ExportState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: marker, options: .atomic)
    }
}
