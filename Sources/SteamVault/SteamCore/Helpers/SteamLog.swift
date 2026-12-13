import Foundation
import OSLog

enum SteamLog {
    enum Severity: String { case debug = "DEBUG", info = "INFO", warning = "WARN", error = "ERROR" }
    private enum LogStream { case app, login, downloads, exports }

    private static let enabledKey = "steamvault.diagnostics.enabled"
    private static let logger = Logger(subsystem: "com.infifunk.steam2ipa", category: "diagnostics")
    private static let queue = DispatchQueue(label: "com.infifunk.steam2ipa.diagnostics")
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    private static var directory: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Diagnostics", isDirectory: true)
    }

    static func beginAppSession() {
        guard isEnabled else { return }
        queue.sync {
            if let directory { try? FileManager.default.removeItem(at: directory) }
        }
        event(code: "SYS-002", message: "Steam2ipa app session started; previous session logs cleared")
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        if enabled { event(code: "SYS-001", message: "Diagnostic logging enabled") }
    }

    // Trace events are included whenever diagnostic logging is enabled.
    static func trace(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        event(code: "DBG-001", severity: .debug, message: message())
    }

    static func event(_ message: String) {
        guard isEnabled else { return }
        event(code: "SYS-000", message: message)
    }

    static func event(code: String, severity: Severity = .info, message: String, details: String? = nil) {
        guard isEnabled else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let detail = details.map { " | details=\($0.replacingOccurrences(of: "\n", with: " "))" } ?? ""
        let line = "\(stamp) [\(severity.rawValue)] [\(code)] \(message)\(detail)"
        let stream = stream(for: code, message: message)

        queue.async {
            guard let directory else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                // The master log is the complete session timeline. Category logs are subsets.
                try append(line, to: directory.appendingPathComponent("Steam2ipa-log.txt"))
                switch stream {
                case .app:
                    break
                case .login:
                    try append(line, to: directory.appendingPathComponent("SteamLogin-log.txt"))
                case .downloads:
                    try append(line, to: directory.appendingPathComponent("GameDownload-log.txt"))
                case .exports:
                    try append(line, to: directory.appendingPathComponent("GameExport-log.txt"))
                }
            } catch {
                logger.error("Could not persist diagnostics: \(error.localizedDescription, privacy: .public)")
            }
        }

        switch severity {
        case .debug: logger.debug("\(line, privacy: .private)")
        case .info: logger.info("\(line, privacy: .private)")
        case .warning: logger.warning("\(line, privacy: .private)")
        case .error: logger.error("\(line, privacy: .private)")
        }
    }

    /// Waits for queued file writes to finish. Use at export checkpoints so
    /// diagnostics survive an abrupt process termination as far as iOS permits.
    static func flush() {
        queue.sync {}
    }

    private static func stream(for code: String, message: String) -> LogStream {
        let normalizedCode = code.uppercased()
        let normalizedMessage = message.lowercased()
        if normalizedCode.hasPrefix("AUTH-") ||
            ["NET-001", "NET-002", "NET-003"].contains(normalizedCode) ||
            normalizedMessage.contains("steam-signin") ||
            normalizedMessage.contains("steam sign-in") ||
            normalizedMessage.contains("steam login") {
            return .login
        }
        if normalizedCode.hasPrefix("ZIP-") || normalizedCode.hasPrefix("EXPORT-") {
            return .exports
        }
        if normalizedCode.hasPrefix("DL-") ||
            ["[steam-depot]", "[steam-redist]", "[steam-dlc]", "[steam-lan]", "[steam-cdn]", "[steam-workshop]", "[steam-record]", "[steam-shared-record]"].contains(where: { normalizedMessage.contains($0) }) {
            return .downloads
        }
        return .app
    }

    private static func append(_ line: String, to file: URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        do {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.synchronize()
            try handle.close()
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        if let size = attributes?[.size] as? NSNumber, size.intValue > 5_000_000 {
            let previous = file.appendingPathExtension("previous")
            try? FileManager.default.removeItem(at: previous)
            try FileManager.default.moveItem(at: file, to: previous)
        }
    }

    private static func readLogOnQueue(named name: String) -> String {
        guard let directory else { return "No diagnostic logs are available." }
        let file = directory.appendingPathComponent(name)
        let previous = file.appendingPathExtension("previous")
        let text = [previous, file]
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
        return text.isEmpty ? "No diagnostic events recorded yet." : text
    }

    static func readLogs() -> String {
        readLog(named: "Steam2ipa-log.txt")
    }

    static func readLog(named name: String) -> String {
        let allowed = ["SteamLogin-log.txt", "GameDownload-log.txt", "GameExport-log.txt", "Steam2ipa-log.txt"]
        guard allowed.contains(name) else { return "No diagnostic logs are available." }
        return queue.sync { readLogOnQueue(named: name) }
    }

    static func exportURL(for name: String) -> URL? {
        let allowed = ["SteamLogin-log.txt", "GameDownload-log.txt", "GameExport-log.txt", "Steam2ipa-log.txt"]
        guard isEnabled, allowed.contains(name) else { return nil }
        return queue.sync {
            let contents = readLogOnQueue(named: name)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do {
                try contents.write(to: url, atomically: true, encoding: .utf8)
                return url
            } catch {
                return nil
            }
        }
    }

    static func clear() {
        queue.sync {
            if let directory { try? FileManager.default.removeItem(at: directory) }
        }
    }
}