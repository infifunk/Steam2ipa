import Foundation
import Darwin
import CommonCrypto

struct LocalArchiveVerificationReport: Sendable {
    let appID: UInt32
    let gameName: String
    let matched: Int
    let missing: Int
    let corrupted: Int
    let unexpected: Int
    let matchedFiles: [String]
    let missingFiles: [String]
    let corruptedFiles: [String]
    let unexpectedFiles: [String]
    var passed: Bool { missing == 0 && corrupted == 0 && unexpected == 0 && matched > 0 }
}

/// Compares a Steam2ipa ZIP with the exact installed package in Downloads.
/// Payload bytes are streamed through one reusable 1 MiB buffer; no file is
/// loaded into Data and no archive entry is extracted.
enum LocalArchiveValidator {
    private static var bufferSize: Int { Steam2ipaPerformanceBudget.ioBufferBytes }

    private static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.lowercased() }
            .joined(separator: "/")
    }

    /// Fill the requested portion of the reusable buffer. POSIX reads may be
    /// short, and EINTR is retryable, so neither is treated as end-of-file.
    private static func readFully(fd: Int32, buffer: inout [UInt8],
                                  count: Int, offset: UInt64) -> Bool {
        guard offset <= UInt64(Int64.max) else { return false }
        var completed = 0
        while completed < count {
            let position = offset + UInt64(completed)
            guard position <= UInt64(Int64.max) else { return false }
            let result = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(fd, base.advanced(by: completed), count - completed, off_t(position))
            }
            if result < 0 {
                if errno == EINTR { continue }
                return false
            }
            if result == 0 { return false }
            completed += result
        }
        return true
    }

    /// Incremental SHA-256 using a caller-owned buffer reused for every file.
    private static func sha256(fd: Int32, offset: UInt64, length: UInt64,
                               buffer: inout [UInt8], fileName: String) throws -> String {
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        var consumed: UInt64 = 0
        while consumed < length {
            try Task.checkCancellation()
            let amount = Int(min(UInt64(buffer.count), length - consumed))
            guard readFully(fd: fd, buffer: &buffer, count: amount, offset: offset + consumed) else {
                throw SteamArchiveValidationError.malformed("could not completely read file while comparing: \(fileName)")
            }
            buffer.withUnsafeBytes { raw in
                _ = CC_SHA256_Update(&context, raw.baseAddress, CC_LONG(amount))
            }
            consumed += UInt64(amount)
        }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func verify(archive: URL, entries: [SteamArchiveEntry], installedRoot: URL,
                       appID: UInt32, gameName: String,
                       progress: @escaping (String, Int, Int) -> Void = { _, _, _ in }) throws -> LocalArchiveVerificationReport {
        let rootName = installedRoot.lastPathComponent
        SteamLog.event(code: "ZIP-LOCAL", message: "Starting installed-file comparison",
            details: "appID=\(appID); archive=\(archive.lastPathComponent); installedRoot=\(rootName); archiveEntries=\(entries.count)")
        var archiveFiles: [String: SteamArchiveEntry] = [:]
        for entry in entries {
            var path = entry.path.replacingOccurrences(of: "\\", with: "/")
            let first = path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            if first.caseInsensitiveCompare(rootName) == .orderedSame {
                path = String(path.dropFirst(first.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            let key = normalized(path)
            guard !key.isEmpty else { continue }
            if archiveFiles[key] != nil {
                throw SteamArchiveValidationError.malformed("duplicate ZIP path: \(entry.path)")
            }
            archiveFiles[key] = entry
        }

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: installedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]) else {
            throw SteamArchiveValidationError.malformed("installed game files could not be read")
        }
        var installedFiles: [String: URL] = [:]
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(installedRoot.standardizedFileURL.path.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let key = normalized(relative)
            if !key.isEmpty { installedFiles[key] = url }
        }
        guard !installedFiles.isEmpty else {
            throw SteamArchiveValidationError.malformed("the installed game folder contains no readable files")
        }

        let archiveFD = Darwin.open(archive.path, O_RDONLY)
        guard archiveFD >= 0 else {
            throw SteamArchiveValidationError.malformed("selected ZIP could not be opened for comparison")
        }
        defer { _ = Darwin.close(archiveFD) }

        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var matched = 0, missing = 0, corrupted = 0
        var matchedNames: [String] = [], missingNames: [String] = [], corruptedNames: [String] = []
        let orderedFiles = installedFiles.sorted(by: { $0.key < $1.key })
        SteamLog.event(code: "ZIP-LOCAL", message: "Installed and archive file indexes ready",
            details: "installedFiles=\(orderedFiles.count); archiveFiles=\(archiveFiles.count); archive=\(archive.lastPathComponent)")

        for (index, pair) in orderedFiles.enumerated() {
            try Task.checkCancellation()
            let (key, localURL) = pair
            let display = String(localURL.path.dropFirst(installedRoot.path.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            Steam2ipaCrashLog.updateValidation(stage: "Comparing installed files",
                currentFile: display, completedFiles: index, totalFiles: orderedFiles.count)
            progress(display, index, orderedFiles.count)
            defer {
                Steam2ipaCrashLog.updateValidation(stage: "Comparing installed files",
                    currentFile: display, completedFiles: index + 1, totalFiles: orderedFiles.count)
                progress(display, index + 1, orderedFiles.count)
            }

            guard let entry = archiveFiles[key] else {
                missing += 1
                missingNames.append(display)
                continue
            }

            let localSize = try localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
            guard localSize >= 0, UInt64(localSize) == entry.uncompressedSize else {
                corrupted += 1
                corruptedNames.append(display + " (size mismatch)")
                continue
            }

            let localFD = Darwin.open(localURL.path, O_RDONLY)
            guard localFD >= 0 else {
                throw SteamArchiveValidationError.malformed("installed file could not be opened: \(display)")
            }
            let hashes: (String, String) = try {
                defer { _ = Darwin.close(localFD) }
                let localHash = try sha256(fd: localFD, offset: 0, length: UInt64(localSize),
                                           buffer: &buffer, fileName: display)
                let archiveHash = try sha256(fd: archiveFD, offset: entry.dataOffset,
                                             length: entry.uncompressedSize, buffer: &buffer,
                                             fileName: entry.path)
                return (localHash, archiveHash)
            }()
            SteamLog.event(code: "ZIP-LOCAL-FILE", message: hashes.0 == hashes.1 ? "Installed file matches ZIP" : "Installed file differs from ZIP",
                details: "file=\(display); bytes=\(localSize); sha256Match=\(hashes.0 == hashes.1)")
            if hashes.0 == hashes.1 {
                matched += 1
                matchedNames.append(display)
            } else {
                corrupted += 1
                corruptedNames.append(display)
            }
        }

        Steam2ipaCrashLog.updateValidation(stage: "Comparing installed files",
            currentFile: "", completedFiles: orderedFiles.count, totalFiles: orderedFiles.count)
        progress("Completed", orderedFiles.count, orderedFiles.count)
        let unexpected = archiveFiles.keys.filter { installedFiles[$0] == nil }.sorted()
        return LocalArchiveVerificationReport(appID: appID, gameName: gameName,
            matched: matched, missing: missing, corrupted: corrupted, unexpected: unexpected.count,
            matchedFiles: matchedNames, missingFiles: missingNames,
            corruptedFiles: corruptedNames, unexpectedFiles: unexpected)
    }
}
