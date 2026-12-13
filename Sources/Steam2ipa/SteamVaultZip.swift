import Foundation
import CryptoKit
import Darwin

struct SteamVaultZipProgress: Sendable {
    let phase: String
    let completed: Int64
    let total: Int64
    let completedFiles: Int
    let totalFiles: Int
    let currentFile: String
    var fraction: Double { total > 0 ? min(1, Double(completed) / Double(total)) : 0 }
}

enum SteamVaultZipError: LocalizedError {
    case archiveTooLarge
    case insufficientStorage
    case unreadableFile(String)
    case verificationFailed(String)
    case memoryLimitExceeded(UInt64)

    var errorDescription: String? {
        switch self {
        case .archiveTooLarge: return "The selected folder exceeds the supported ZIP64 limits."
        case .insufficientStorage: return "Not enough free storage to safely create this ZIP. Free up space and try again."
        case .unreadableFile(let name): return "Couldn't read \(name) while creating the ZIP."
        case .verificationFailed(let name): return "ZIP verification failed for \(name). The archive will not be exported."
        case .memoryLimitExceeded(let bytes): return "Export paused because SteamVault reached its configured Performance memory safety limit (\(bytes / 1_048_576) MiB). Retry after closing other apps."
        }
    }
}

/// Creates an uncompressed ZIP64 archive and validates each file's archived
/// CRC immediately after that file is written.
enum SteamVaultZip {
    // Keep transient ZIP buffers small. The exporter is disk-backed and must not
    // scale its resident memory with the size of the game folder.
    private static var chunkSize: Int { SteamVaultPerformanceBudget.ioBufferBytes }
    private static var memorySafetyLimit: UInt64 { SteamVaultPerformanceBudget.exportFootprintLimit }
    private static let memoryLogInterval: UInt64 = 64 * 1024 * 1024

    private struct Entry: Codable {
        let name: Data
        let crc: UInt32
        let sha256: String
        let size: UInt64
        let localOffset: UInt64
        let dataOffset: UInt64
        let isDirectory: Bool
    }

    private struct ResumeJournal: Codable {
        let sourcePath: String
        let destinationPath: String
        let totalBytes: Int64
        let totalFiles: Int
        var entries: [Entry]
        var offset: UInt64
        var processedBytes: Int64
        var verifiedFiles: Int
        var completedPaths: Set<String>
    }

    static func create(from folder: URL, to destination: URL,
                        progress: @Sendable (SteamVaultZipProgress) -> Void = { _ in }) throws {
        let fm = FileManager.default
        let root = folder.standardizedFileURL
        SteamLog.event(code: "ZIP-001", message: "Game export ZIP scan started")
        guard let enumerator = fm.enumerator(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]) else {
            throw SteamVaultZipError.unreadableFile(root.lastPathComponent)
        }

        var totalBytes: Int64 = 0
        var expectedFiles = 0
        var expectedPaths = Set<String>()
        progress(SteamVaultZipProgress(phase: "Scanning files", completed: 0, total: 1,
                                       completedFiles: 0, totalFiles: 0, currentFile: ""))
        while let url = enumerator.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values.isDirectory != true {
                guard expectedFiles < 200_000 else { throw SteamVaultZipError.archiveTooLarge }
                let fileBytes = Int64(values.fileSize ?? 0)
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(fileBytes)
                guard !overflow, nextTotal >= 0 else { throw SteamVaultZipError.archiveTooLarge }
                totalBytes = nextTotal
                expectedFiles += 1
                expectedPaths.insert(String(url.standardizedFileURL.path.dropFirst(root.path.count)))
            }
        }
        SteamLog.event(code: "ZIP-002", message: "Game export file scan completed", details: "total_bytes=\(totalBytes)")
        let journalURL = destination.appendingPathExtension("resume.json")
        var resumeState: ResumeJournal?
        if let journalAttributes = try? fm.attributesOfItem(atPath: journalURL.path),
           let journalSize = journalAttributes[.size] as? NSNumber,
           journalSize.uint64Value <= UInt64(SteamVaultPerformanceBudget.manifestPayloadLimitBytes),
           let data = try? Data(contentsOf: journalURL),
           let saved = try? JSONDecoder().decode(ResumeJournal.self, from: data),
           saved.entries.count <= 200_000, saved.completedPaths.count <= 200_000,
           saved.sourcePath == root.path,
           saved.destinationPath == destination.path,
           saved.totalBytes == totalBytes,
           saved.totalFiles == expectedFiles,
           let attributes = try? fm.attributesOfItem(atPath: destination.path),
           let archiveSize = attributes[.size] as? NSNumber,
           archiveSize.uint64Value >= saved.offset,
           validateResume(saved, root: root, archive: destination, progress: progress) {
            resumeState = saved
        }

        // A fresh STORE archive needs roughly the source size again. On resume,
        // only the not-yet-written bytes plus 1 GiB of safety headroom are needed.
        let remainingBytes = max(0, totalBytes - (resumeState?.processedBytes ?? 0))
        let capacityURL = FileManager.default.temporaryDirectory
        if let available = try? capacityURL.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage,
           available < remainingBytes + 1_073_741_824 {
            SteamLog.event(code: "ZIP-SPACE", severity: .error,
                message: "Insufficient free storage for ZIP export")
            SteamLog.flush()
            throw SteamVaultZipError.insufficientStorage
        }
        progress(SteamVaultZipProgress(phase: "Preparing archive", completed: 0, total: max(totalBytes, 1),
                                       completedFiles: 0, totalFiles: expectedFiles, currentFile: ""))
        guard let writerEnumerator = fm.enumerator(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]) else {
            throw SteamVaultZipError.unreadableFile(root.lastPathComponent)
        }
        if resumeState == nil {
            try? fm.removeItem(at: destination)
            try? fm.removeItem(at: journalURL)
            guard fm.createFile(atPath: destination.path, contents: Data()) else {
                throw SteamVaultZipError.unreadableFile(destination.lastPathComponent)
            }
        } else {
            SteamLog.event(code: "ZIP-RESUME", message: "Resuming interrupted ZIP export",
                details: "completed_files=\(resumeState?.verifiedFiles ?? 0), completed_bytes=\(resumeState?.processedBytes ?? 0)")
            SVCrashLog.updateExport(currentFile: "Resuming from last verified file",
                completedBytes: resumeState?.processedBytes ?? 0,
                completedFiles: resumeState?.verifiedFiles ?? 0)
        }

        do {
            let output = try FileHandle(forUpdating: destination)
            defer { try? output.close() }
            var entries: [Entry] = resumeState?.entries ?? []
            var offset: UInt64 = resumeState?.offset ?? 0
            var processedBytes: Int64 = resumeState?.processedBytes ?? 0
            var verifiedFiles = resumeState?.verifiedFiles ?? 0
            var completedPaths: Set<String> = resumeState?.completedPaths ?? []
            var seenPaths = Set(completedPaths.filter { expectedPaths.contains($0) })
            if resumeState != nil {
                try output.truncate(atOffset: offset)
                try output.seek(toOffset: offset)
            }
            SteamLog.event(code: "ZIP-003", message: resumeState == nil
                ? "Game export ZIP creation started" : "Game export ZIP resumed",
                details: "total_bytes=\(totalBytes), completed_bytes=\(processedBytes)")
            progress(SteamVaultZipProgress(
                phase: resumeState == nil ? "Creating & verifying ZIP" : "Resuming ZIP export",
                completed: processedBytes, total: max(totalBytes, 1),
                completedFiles: verifiedFiles, totalFiles: expectedFiles, currentFile: ""))
            while let url = writerEnumerator.nextObject() as? URL {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let isDirectory = values.isDirectory == true
                let sourceRelativePath = String(url.standardizedFileURL.path.dropFirst(root.path.count))
                if completedPaths.contains(sourceRelativePath) {
                    if !isDirectory { seenPaths.insert(sourceRelativePath) }
                    continue
                }
                if !isDirectory { seenPaths.insert(sourceRelativePath) }
                let relative = String(url.standardizedFileURL.path.dropFirst(root.path.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let entryPath = root.lastPathComponent + "/" + relative + (isDirectory ? "/" : "")
                guard let name = entryPath.data(using: .utf8), name.count <= Int(UInt16.max) else {
                    throw SteamVaultZipError.unreadableFile(url.lastPathComponent)
                }

                let localOffset = offset
                let usesDataDescriptor = !isDirectory
                var extra = Data()
                extra.u16(0x0001); extra.u16(16)
                extra.u64(0); extra.u64(0)

                var header = Data()
                header.u32(0x04034b50)
                header.u16(45)
                header.u16(usesDataDescriptor ? 0x0808 : 0x0800)
                header.u16(0)
                header.u16(0); header.u16(0)
                header.u32(0)
                header.u32(UInt32.max); header.u32(UInt32.max)
                header.u16(UInt16(name.count)); header.u16(UInt16(extra.count))
                header.append(name); header.append(extra)
                try output.write(contentsOf: header)
                offset += UInt64(header.count)
                let dataOffset = offset

                var size: UInt64 = 0
                var crc: UInt32 = 0
                var sha256 = ""
                if !isDirectory {
                    // Calculate source CRC while copying, avoiding a separate
                    // full read of every source file before it is archived.
                    var lastProgressBytes: UInt64 = 0
                    var lastCheckpointBytes: UInt64 = 0
                    let copied = try copyFile(url, to: output) { fileBytes in
                        let overallBytes = processedBytes + Int64(fileBytes)
                        if fileBytes - lastProgressBytes >= 16 * 1024 * 1024 {
                            lastProgressBytes = fileBytes
                            progress(SteamVaultZipProgress(phase: "Creating & verifying ZIP",
                                completed: overallBytes, total: max(totalBytes, 1),
                                completedFiles: verifiedFiles, totalFiles: expectedFiles,
                                currentFile: relative))
                        }
                        if fileBytes - lastCheckpointBytes >= memoryLogInterval {
                            lastCheckpointBytes = fileBytes
                            let resident = residentMemoryBytes()
                            if let resident, resident >= memorySafetyLimit {
                                SteamLog.event(code: "ZIP-MEMORY-LIMIT", severity: .error,
                                    message: "ZIP export paused at memory safety limit",
                                    details: "resident_bytes=\(resident), file=\(relative), file_bytes=\(fileBytes)")
                                SteamLog.flush()
                                throw SteamVaultZipError.memoryLimitExceeded(resident)
                            }
                            SVCrashLog.updateExport(currentFile: relative,
                                completedBytes: overallBytes, completedFiles: verifiedFiles)
                            SteamLog.event(code: "ZIP-PROGRESS", message: "Large file export checkpoint",
                                details: "file=\(relative), file_bytes=\(fileBytes), total_bytes=\(overallBytes), physical_footprint_bytes=\(resident ?? 0), chunk_bytes=\(chunkSize)")
                            SteamLog.flush()
                        }
                    }
                    size = copied.size
                    crc = copied.crc
                    sha256 = copied.sha256
                    offset += size

                    // Verify the actual archived bytes before proceeding.
                    let archived = try checksum(handle: output, offset: dataOffset, size: size)
                    guard archived.crc == crc, archived.sha256 == copied.sha256 else {
                        throw SteamVaultZipError.verificationFailed(url.lastPathComponent)
                    }

                    var descriptor = Data()
                    descriptor.u32(0x08074b50)
                    descriptor.u32(crc)
                    descriptor.u64(size)
                    descriptor.u64(size)
                    try output.write(contentsOf: descriptor)
                    offset += UInt64(descriptor.count)
                    try output.seek(toOffset: offset)

                    processedBytes += Int64(size)
                    verifiedFiles += 1
                    SVCrashLog.updateExport(currentFile: relative,
                        completedBytes: processedBytes, completedFiles: verifiedFiles)
                    SteamLog.event(code: "ZIP-FILE", message: "ZIP file completed and verified",
                        details: "file=\(relative), bytes=\(size), completed=\(verifiedFiles)/\(expectedFiles)")
                    SteamLog.flush()
                    progress(SteamVaultZipProgress(phase: "Creating & verifying ZIP",
                                                   completed: processedBytes, total: max(totalBytes, 1),
                                                   completedFiles: verifiedFiles, totalFiles: expectedFiles,
                                                   currentFile: relative))
                    if verifiedFiles % 100 == 0 {
                        SteamLog.event(code: "ZIP-VERIFY", message: "Individual ZIP file checksums verified",
                                       details: "entries=\(verifiedFiles), verified_bytes=\(processedBytes), last_file=\(url.lastPathComponent)")
                    }
                }

                entries.append(Entry(name: name, crc: crc, sha256: sha256, size: size,
                    localOffset: localOffset, dataOffset: dataOffset, isDirectory: isDirectory))
                completedPaths.insert(sourceRelativePath)
                try output.synchronize()
                let checkpoint = ResumeJournal(sourcePath: root.path, destinationPath: destination.path,
                    totalBytes: totalBytes, totalFiles: expectedFiles, entries: entries, offset: offset,
                    processedBytes: processedBytes, verifiedFiles: verifiedFiles,
                    completedPaths: completedPaths)
                let checkpointData = try JSONEncoder().encode(checkpoint)
                try checkpointData.write(to: journalURL, options: .atomic)
            }

            guard seenPaths == expectedPaths, verifiedFiles == expectedFiles else {
                let missing = expectedPaths.subtracting(seenPaths).first ?? "source folder changed during export"
                throw SteamVaultZipError.verificationFailed(missing)
            }
            let centralOffset = offset
            for entry in entries {
                var extra = Data()
                extra.u16(0x0001); extra.u16(24)
                extra.u64(entry.size); extra.u64(entry.size); extra.u64(entry.localOffset)

                var record = Data()
                record.u32(0x02014b50)
                record.u16(45); record.u16(45)
                record.u16(entry.isDirectory ? 0x0800 : 0x0808); record.u16(0)
                record.u16(0); record.u16(0)
                record.u32(entry.crc)
                record.u32(UInt32.max); record.u32(UInt32.max)
                record.u16(UInt16(entry.name.count)); record.u16(UInt16(extra.count))
                record.u16(0); record.u16(0); record.u16(0)
                record.u32(entry.isDirectory ? 0x10 : 0)
                record.u32(UInt32.max)
                record.append(entry.name); record.append(extra)
                try output.write(contentsOf: record)
                offset += UInt64(record.count)
            }

            let centralSize = offset - centralOffset
            let zip64EndOffset = offset
            var zip64End = Data()
            zip64End.u32(0x06064b50)
            zip64End.u64(44)
            zip64End.u16(45); zip64End.u16(45)
            zip64End.u32(0); zip64End.u32(0)
            zip64End.u64(UInt64(entries.count)); zip64End.u64(UInt64(entries.count))
            zip64End.u64(centralSize); zip64End.u64(centralOffset)
            try output.write(contentsOf: zip64End)

            var locator = Data()
            locator.u32(0x07064b50); locator.u32(0)
            locator.u64(zip64EndOffset); locator.u32(1)
            try output.write(contentsOf: locator)

            var end = Data()
            end.u32(0x06054b50); end.u16(0); end.u16(0)
            end.u16(UInt16.max); end.u16(UInt16.max)
            end.u32(UInt32.max); end.u32(UInt32.max); end.u16(0)
            try output.write(contentsOf: end)
            try output.synchronize()
            try output.close()

            SteamLog.event(code: "ZIP-004", message: "Game export ZIP file created", details: "entries=\(entries.count), archive_bytes=\(offset)")
            SteamLog.event(code: "ZIP-005", message: "Game export ZIP structure verification started",
                           details: "file_checksums=verified_during_creation")
            try verify(entries: entries, archive: destination,
                       centralOffset: centralOffset, centralSize: centralSize,
                       zip64EndOffset: zip64EndOffset)
            SteamLog.event(code: "ZIP-006", message: "Game export ZIP verification completed", details: "entries=\(entries.count), source_bytes=\(totalBytes)")
            let reportURL = destination.deletingPathExtension().appendingPathExtension("verification.txt")
            var report = [
                "STEAMVAULT EXPORT VERIFICATION",
                "Result: PASS",
                "Verified files: \(verifiedFiles)",
                "Missing files: 0",
                "Unexpected files: 0",
                "Source bytes: \(totalBytes)",
                "ZIP structure: PASS",
                "Per-file CRC32: PASS",
                "Per-file SHA-256: PASS",
                "",
                "SHA-256 FILE MANIFEST"
            ]
            for entry in entries where !entry.isDirectory {
                report.append("\(entry.sha256)  \(String(data: entry.name, encoding: .utf8) ?? "unknown")")
            }
            try report.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)
            try? fm.removeItem(at: journalURL)
            SVCrashLog.finishExport()
            progress(SteamVaultZipProgress(phase: "Verified", completed: max(totalBytes, 1),
                                           total: max(totalBytes, 1), completedFiles: verifiedFiles,
                                           totalFiles: expectedFiles, currentFile: ""))
        } catch {
            SteamLog.event(code: "ZIP-099", severity: .error,
                message: "Game export ZIP creation or verification failed; last complete-file checkpoint retained",
                details: error.localizedDescription)
            SteamLog.flush()
            // Keep the partial archive and its last durable file-boundary journal.
            // A retry will truncate any incomplete tail and continue safely.
            throw error
        }
    }

    private static func checksum(handle: FileHandle, offset: UInt64, size: UInt64) throws -> (crc: UInt32, sha256: String) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 64)
        defer { buffer.deallocate() }
        var remaining = size
        var position = off_t(offset)
        var crc: UInt32 = 0xFFFFFFFF
        var hasher = SHA256()
        while remaining > 0 {
            let requested = Int(min(UInt64(chunkSize), remaining))
            let count = pread(handle.fileDescriptor, buffer, requested, position)
            if count < 0 {
                if errno == EINTR { continue }
                throw SteamVaultZipError.verificationFailed("unable to read ZIP data")
            }
            guard count > 0 else {
                throw SteamVaultZipError.verificationFailed("unexpected end of ZIP")
            }
            let bytes = UnsafeRawBufferPointer(start: buffer, count: count)
            crc = updateCRC(crc, with: bytes)
            hasher.update(bufferPointer: bytes)
            remaining -= UInt64(count)
            position += off_t(count)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (crc ^ 0xFFFFFFFF, digest)
    }

    /// Re-check both the original source files and their completed ZIP payloads
    /// before trusting a checkpoint after an app/process interruption.
    private static func validateResume(_ journal: ResumeJournal, root: URL, archive: URL,
                                       progress: @Sendable (SteamVaultZipProgress) -> Void) -> Bool {
        guard journal.entries.count <= 200_000, journal.completedPaths.count <= 200_000 else { return false }
        do {
            var validatedBytes: Int64 = 0
            var validatedFiles = 0
            let archiveHandle = try FileHandle(forReadingFrom: archive)
            defer { try? archiveHandle.close() }
            let prefix = root.lastPathComponent + "/"
            for entry in journal.entries where !entry.isDirectory {
                guard let name = String(data: entry.name, encoding: .utf8),
                      name.hasPrefix(prefix) else { return false }
                let relative = String(name.dropFirst(prefix.count))
                let sourceURL = root.appendingPathComponent(relative)
                let values = try sourceURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                guard values.isDirectory != true,
                      let fileSize = values.fileSize,
                      UInt64(fileSize) == entry.size else { return false }
                let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
                let sourceChecksum: (crc: UInt32, sha256: String)
                do {
                    sourceChecksum = try checksum(handle: sourceHandle, offset: 0, size: entry.size)
                    try sourceHandle.close()
                } catch {
                    try? sourceHandle.close()
                    throw error
                }
                let archivedChecksum = try checksum(handle: archiveHandle,
                    offset: entry.dataOffset, size: entry.size)
                guard sourceChecksum.crc == entry.crc,
                      sourceChecksum.sha256 == entry.sha256,
                      archivedChecksum.crc == entry.crc,
                      archivedChecksum.sha256 == entry.sha256 else { return false }
                validatedBytes += Int64(entry.size)
                validatedFiles += 1
                SVCrashLog.updateExport(currentFile: relative,
                    completedBytes: validatedBytes, completedFiles: validatedFiles)
                progress(SteamVaultZipProgress(phase: "Validating resume checkpoint",
                    completed: validatedBytes, total: max(journal.processedBytes, 1),
                    completedFiles: validatedFiles, totalFiles: journal.verifiedFiles,
                    currentFile: relative))
            }
            return true
        } catch {
            return false
        }
    }

    /// Copies with one reusable native buffer to avoid per-chunk Foundation allocations.
    private static func copyFile(_ url: URL, to output: FileHandle,
                                 onChunk: (UInt64) throws -> Void) throws -> (size: UInt64, crc: UInt32, sha256: String) {
        let inputFD = open(url.path, O_RDONLY)
        guard inputFD >= 0 else { throw SteamVaultZipError.unreadableFile(url.lastPathComponent) }
        defer { _ = close(inputFD) }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 64)
        defer { buffer.deallocate() }

        var total: UInt64 = 0
        var crc: UInt32 = 0xFFFFFFFF
        var hasher = SHA256()
        while true {
            let bytesRead = Darwin.read(inputFD, buffer, chunkSize)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                throw SteamVaultZipError.unreadableFile(url.lastPathComponent)
            }
            if bytesRead == 0 { break }
            var written = 0
            while written < bytesRead {
                let count = Darwin.write(output.fileDescriptor, buffer.advanced(by: written), bytesRead - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw SteamVaultZipError.unreadableFile(url.lastPathComponent)
                }
                if count == 0 { throw SteamVaultZipError.unreadableFile(url.lastPathComponent) }
                written += count
            }
            let bytes = UnsafeRawBufferPointer(start: buffer, count: bytesRead)
            total += UInt64(bytesRead)
            crc = updateCRC(crc, with: bytes)
            hasher.update(bufferPointer: bytes)
            try onChunk(total)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, crc ^ 0xFFFFFFFF, digest)
    }

    /// Use iOS physical footprint rather than RSS, which can include reclaimable mapped pages.
    private static func residentMemoryBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) /
            mach_msg_type_number_t(MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return UInt64(info.phys_footprint)
    }

    private static func verify(entries: [Entry], archive: URL,
        centralOffset: UInt64, centralSize: UInt64, zip64EndOffset: UInt64) throws {
        let archiveHandle = try FileHandle(forReadingFrom: archive)
        defer { try? archiveHandle.close() }

        try archiveHandle.seek(toOffset: centralOffset)
        for entry in entries {
            let fixed = try readExact(archiveHandle, count: 46)
            guard fixed.u32(at: 0) == 0x02014b50,
                  fixed.u32(at: 16) == entry.crc,
                  fixed.u32(at: 20) == UInt32.max,
                  fixed.u32(at: 24) == UInt32.max,
                  fixed.u32(at: 42) == UInt32.max else {
                throw SteamVaultZipError.verificationFailed(String(data: entry.name, encoding: .utf8) ?? "central directory")
            }
            let nameLength = Int(fixed.u16(at: 28))
            let extraLength = Int(fixed.u16(at: 30))
            let commentLength = Int(fixed.u16(at: 32))
            let name = try readExact(archiveHandle, count: nameLength)
            let extra = try readExact(archiveHandle, count: extraLength)
            _ = try readExact(archiveHandle, count: commentLength)
            guard name == entry.name,
                  extra.u16(at: 0) == 0x0001,
                  extra.u16(at: 2) == 24,
                  extra.u64(at: 4) == entry.size,
                  extra.u64(at: 12) == entry.size,
                  extra.u64(at: 20) == entry.localOffset else {
                throw SteamVaultZipError.verificationFailed(String(data: entry.name, encoding: .utf8) ?? "central directory")
            }

            let saved = try archiveHandle.offset()
            try archiveHandle.seek(toOffset: entry.localOffset)
            let local = try readExact(archiveHandle, count: 30)
            let localNameLength = Int(local.u16(at: 26))
            let localExtraLength = Int(local.u16(at: 28))
            let localName = try readExact(archiveHandle, count: localNameLength)
            let localExtra = try readExact(archiveHandle, count: localExtraLength)
            let hasDescriptor = !entry.isDirectory
            guard local.u32(at: 0) == 0x04034b50,
                  local.u16(at: 6) == (hasDescriptor ? 0x0808 : 0x0800),
                  local.u16(at: 8) == 0,
                  local.u32(at: 14) == 0,
                  localName == entry.name,
                  localExtra.u16(at: 0) == 0x0001,
                  localExtra.u16(at: 2) == 16,
                  localExtra.u64(at: 4) == 0,
                  localExtra.u64(at: 12) == 0 else {
                throw SteamVaultZipError.verificationFailed(String(data: entry.name, encoding: .utf8) ?? "local header")
            }
            if hasDescriptor {
                try archiveHandle.seek(toOffset: entry.dataOffset + entry.size)
                let descriptor = try readExact(archiveHandle, count: 24)
                guard descriptor.u32(at: 0) == 0x08074b50,
                      descriptor.u32(at: 4) == entry.crc,
                      descriptor.u64(at: 8) == entry.size,
                      descriptor.u64(at: 16) == entry.size else {
                    throw SteamVaultZipError.verificationFailed(String(data: entry.name, encoding: .utf8) ?? "data descriptor")
                }
            }
            try archiveHandle.seek(toOffset: saved)


        }

        let expectedCentralEnd = centralOffset + centralSize
        guard try archiveHandle.offset() == expectedCentralEnd else {
            throw SteamVaultZipError.verificationFailed("central directory length")
        }
        try archiveHandle.seek(toOffset: zip64EndOffset)
        let zip64End = try readExact(archiveHandle, count: 56)
        guard zip64End.u32(at: 0) == 0x06064b50,
              zip64End.u64(at: 4) == 44,
              zip64End.u64(at: 24) == UInt64(entries.count),
              zip64End.u64(at: 32) == UInt64(entries.count),
              zip64End.u64(at: 40) == centralSize,
              zip64End.u64(at: 48) == centralOffset else {
            throw SteamVaultZipError.verificationFailed("ZIP64 end record")
        }
        let locator = try readExact(archiveHandle, count: 20)
        guard locator.u32(at: 0) == 0x07064b50,
              locator.u32(at: 4) == 0,
              locator.u64(at: 8) == zip64EndOffset,
              locator.u32(at: 16) == 1 else {
            throw SteamVaultZipError.verificationFailed("ZIP64 locator")
        }
        let end = try readExact(archiveHandle, count: 22)
        guard end.u32(at: 0) == 0x06054b50,
              end.u16(at: 8) == UInt16.max,
              end.u16(at: 10) == UInt16.max,
              end.u32(at: 12) == UInt32.max,
              end.u32(at: 16) == UInt32.max,
              end.u16(at: 20) == 0 else {
            throw SteamVaultZipError.verificationFailed("ZIP end record")
        }
        let archiveLength = try archiveHandle.offset()
        guard archiveLength == zip64EndOffset + 56 + 20 + 22 else {
            throw SteamVaultZipError.verificationFailed("archive length")
        }
    }

    private static func readExact(_ handle: FileHandle, count: Int) throws -> Data {
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw SteamVaultZipError.verificationFailed("unexpected end of ZIP") }
        return data
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB88320 : value >> 1
        }
        return value
    }

    /// Table-driven CRC32 avoids eight bit-iterations for every byte. Large
    /// BA2 files otherwise spend excessive CPU time in the export hot path.
    private static func updateCRC(_ crc: UInt32, with data: Data) -> UInt32 {
        var value = crc
        for byte in data {
            let index = Int((value ^ UInt32(byte)) & 0xFF)
            value = crcTable[index] ^ (value >> 8)
        }
        return value
    }

    private static func updateCRC(_ crc: UInt32, with bytes: UnsafeRawBufferPointer) -> UInt32 {
        var value = crc
        for byte in bytes {
            let index = Int((value ^ UInt32(byte)) & 0xFF)
            value = crcTable[index] ^ (value >> 8)
        }
        return value
    }
}

private extension Data {
    func u16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }
    func u32(at offset: Int) -> UInt32 {
        UInt32(self[offset]) | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16) | (UInt32(self[offset + 3]) << 24)
    }
    func u64(at offset: Int) -> UInt64 {
        UInt64(u32(at: offset)) | (UInt64(u32(at: offset + 4)) << 32)
    }
    mutating func u16(_ value: UInt16) {
        append(UInt8(value & 0xFF)); append(UInt8((value >> 8) & 0xFF))
    }
    mutating func u32(_ value: UInt32) {
        append(UInt8(value & 0xFF)); append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF)); append(UInt8((value >> 24) & 0xFF))
    }
    mutating func u64(_ value: UInt64) {
        u32(UInt32(value & 0xFFFFFFFF)); u32(UInt32(value >> 32))
    }
}
