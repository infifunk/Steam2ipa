import Foundation
import Darwin
import CommonCrypto

struct SteamArchiveVerificationReport: Sendable {
    let appID: UInt32
    let gameName: String
    let matched: Int
    let missing: Int
    let corrupted: Int
    let unexpected: Int
    let depotRecords: [String]
    let matchedFiles: [String]
    let missingFiles: [String]
    let corruptedFiles: [String]
    let unexpectedFiles: [String]
    var passed: Bool { missing == 0 && corrupted == 0 && unexpected == 0 && matched > 0 }
}

enum SteamArchiveValidationError: LocalizedError {
    case malformed(String)
    case unsupportedCompression(String)
    case unsafePath(String)

    /// Stable IDs are shared with the support reference and diagnostic logs.
    var errorID: String {
        switch self {
        case .malformed: return "SV-ZIP-001"
        case .unsupportedCompression: return "SV-ZIP-002"
        case .unsafePath: return "SV-ZIP-003"
        }
    }

    var errorDescription: String? {
        let detail: String
        switch self {
        case .malformed(let reason): detail = "Invalid ZIP archive: \(reason)"
        case .unsupportedCompression(let name): detail = "Unsupported ZIP compression in \(name). Steam2ipa Store-mode ZIPs are required."
        case .unsafePath(let name): detail = "The archive contains an unsafe path: \(name)"
        }
        return "[\(errorID)] \(detail)"
    }
}

struct SteamArchiveEntry: Sendable {
    let path: String
    let crc32: UInt32
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let method: UInt16
    let dataOffset: UInt64
}

enum SteamArchiveReader {
    /// pread may legally return a short read. Fill the requested buffer unless
    /// EOF or a non-retryable POSIX error is encountered.
    private static func readFully(fd: Int32, buffer: inout [UInt8], count: Int, offset: UInt64) -> Bool {
        var completed = 0
        while completed < count {
            let result = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(fd, base.advanced(by: completed), count - completed,
                             off_t(offset + UInt64(completed)))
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

    private static func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[o]) | UInt16(d[o+1]) << 8 }
    private static func u32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) | UInt32(d[o+1]) << 8 | UInt32(d[o+2]) << 16 | UInt32(d[o+3]) << 24
    }
    private static func u64(_ d: Data, _ o: Int) -> UInt64 { UInt64(u32(d,o)) | UInt64(u32(d,o+4)) << 32 }

    /// Reads only ZIP metadata. File payloads stay inside the selected archive.
    static func entries(in archive: URL) throws -> [SteamArchiveEntry] {
        let h = try FileHandle(forReadingFrom: archive)
        defer { try? h.close() }
        let length = try h.seekToEnd()
        guard length >= 22 else { throw SteamArchiveValidationError.malformed("end record is missing") }
        let tailCount = Int(min(length, 65_557))
        try h.seek(toOffset: length - UInt64(tailCount))
        let tail = try h.read(upToCount: tailCount) ?? Data()
        guard tail.count >= 22, let eocd = (0...(tail.count - 22)).reversed().first(where: {
            tail[$0] == 0x50 && tail[$0+1] == 0x4b && tail[$0+2] == 0x05 && tail[$0+3] == 0x06
        }) else { throw SteamArchiveValidationError.malformed("end record not found") }
        var count = UInt64(u16(tail,eocd+10))
        var cdSize = UInt64(u32(tail,eocd+12))
        var cdOffset = UInt64(u32(tail,eocd+16))
        if count == UInt64(UInt16.max) || cdSize == UInt64(UInt32.max) || cdOffset == UInt64(UInt32.max) {
            let absolute = length - UInt64(tailCount) + UInt64(eocd)
            guard absolute >= 20 else { throw SteamArchiveValidationError.malformed("ZIP64 locator missing") }
            try h.seek(toOffset: absolute - 20)
            let locator = try h.read(upToCount: 20) ?? Data()
            guard locator.count == 20, u32(locator,0) == 0x07064b50 else { throw SteamArchiveValidationError.malformed("ZIP64 locator invalid") }
            try h.seek(toOffset: u64(locator,8))
            let record = try h.read(upToCount: 56) ?? Data()
            guard record.count == 56, u32(record,0) == 0x06064b50 else { throw SteamArchiveValidationError.malformed("ZIP64 end record invalid") }
            count = u64(record,32); cdSize = u64(record,40); cdOffset = u64(record,48)
        }
        guard count <= 200_000, cdOffset <= length, cdSize <= length - cdOffset, cdSize <= min(32 * 1024 * 1024, Int(Steam2ipaPerformanceBudget.selectedBytes / 32)) else {
            throw SteamArchiveValidationError.malformed("central directory exceeds safe limits")
        }
        try h.seek(toOffset: cdOffset)
        let cd = try h.read(upToCount: Int(cdSize)) ?? Data()
        guard cd.count == Int(cdSize) else { throw SteamArchiveValidationError.malformed("central directory truncated") }
        var result: [SteamArchiveEntry] = []
        var cursor = 0
        for _ in 0..<count {
            guard cursor + 46 <= cd.count, u32(cd,cursor) == 0x02014b50 else {
                throw SteamArchiveValidationError.malformed("central directory entry invalid")
            }
            let flags = u16(cd,cursor+8), method = u16(cd,cursor+10), crc = u32(cd,cursor+16)
            var compressed = UInt64(u32(cd,cursor+20)), uncompressed = UInt64(u32(cd,cursor+24))
            let nameLen = Int(u16(cd,cursor+28)), extraLen = Int(u16(cd,cursor+30)), commentLen = Int(u16(cd,cursor+32))
            var localOffset = UInt64(u32(cd,cursor+42))
            let end = cursor + 46 + nameLen + extraLen + commentLen
            guard end <= cd.count else { throw SteamArchiveValidationError.malformed("entry exceeds central directory") }
            let nameData = cd.subdata(in:(cursor+46)..<(cursor+46+nameLen))
            guard let name = String(data:nameData,encoding:.utf8) ?? String(data:nameData,encoding:.isoLatin1) else {
                throw SteamArchiveValidationError.malformed("filename encoding invalid")
            }
            let extraStart = cursor + 46 + nameLen
            if compressed == UInt64(UInt32.max) || uncompressed == UInt64(UInt32.max) || localOffset == UInt64(UInt32.max) {
                var x = extraStart
                while x + 4 <= extraStart + extraLen {
                    let tag = u16(cd,x), n = Int(u16(cd,x+2)); x += 4
                    guard x+n <= extraStart+extraLen else { break }
                    if tag == 1 {
                        var p=x
                        if uncompressed == UInt64(UInt32.max), p+8 <= x+n { uncompressed=u64(cd,p); p += 8 }
                        if compressed == UInt64(UInt32.max), p+8 <= x+n { compressed=u64(cd,p); p += 8 }
                        if localOffset == UInt64(UInt32.max), p+8 <= x+n { localOffset=u64(cd,p) }
                        break
                    }
                    x += n
                }
            }
            guard flags & 1 == 0 else { throw SteamArchiveValidationError.malformed("encrypted entries are not supported") }
            guard !name.hasPrefix("/"), !name.contains(":"), !name.split(separator:"/").contains("..") else {
                throw SteamArchiveValidationError.unsafePath(name)
            }
            if !name.hasSuffix("/") {
                guard method == 0 else { throw SteamArchiveValidationError.unsupportedCompression(name) }
                guard compressed == uncompressed, localOffset <= length, length - localOffset >= 30 else {
                    throw SteamArchiveValidationError.malformed("stored entry size or offset invalid: \(name)")
                }
                try h.seek(toOffset: localOffset)
                let local = try h.read(upToCount: 30) ?? Data()
                guard local.count == 30, u32(local,0) == 0x04034b50 else {
                    throw SteamArchiveValidationError.malformed("local header invalid: \(name)")
                }
                let dataOffset = localOffset + 30 + UInt64(u16(local,26)) + UInt64(u16(local,28))
                guard dataOffset <= length, compressed <= length - dataOffset else {
                    throw SteamArchiveValidationError.malformed("entry data outside archive: \(name)")
                }
                result.append(SteamArchiveEntry(path:name, crc32:crc, compressedSize:compressed,
                                                uncompressedSize:uncompressed, method:method, dataOffset:dataOffset))
            }
            cursor = end
        }
        return result
    }

    /// Verifies ZIP entries using a fixed 1 MiB working buffer.
    /// Depot chunks are hashed incrementally rather than loaded whole.
    static func verify(_ entry: SteamArchiveEntry, archive: URL, chunks: [DepotManifest.ChunkEntry]) throws -> [Bool] {
        SteamLog.event(code: "ZIP-IO", message: "Opening ZIP for depot verification",
            details: "archive=\(archive.lastPathComponent); entry=\(entry.path); offset=\(entry.dataOffset); size=\(entry.uncompressedSize); chunks=\(chunks.count)")
        let fd = open(archive.path, O_RDONLY)
        guard fd >= 0 else {
            let openError = errno
            SteamLog.event(code: "ZIP-IO", severity: .error, message: "Could not open ZIP for depot verification",
                details: "archive=\(archive.lastPathComponent); errno=\(openError); error=\(String(cString: strerror(openError))); pathLength=\(archive.path.utf8.count)")
            throw SteamArchiveValidationError.malformed("archive could not be opened (POSIX errno \(openError))")
        }
        defer { close(fd) }
        SteamLog.event(code: "ZIP-IO", message: "ZIP opened for depot verification",
            details: "archive=\(archive.lastPathComponent); descriptor=\(fd)")
        let bufferSize = Steam2ipaPerformanceBudget.ioBufferBytes
        var results = [Bool](repeating: false, count: chunks.count)
        for (index, chunk) in chunks.enumerated() {
            if index % 16 == 0 {
                SteamLog.event(code: "ZIP-CHUNK", message: "Depot chunk verification checkpoint",
                    details: "file=\(entry.path); chunk=\(index + 1)/\(chunks.count); offset=\(chunk.offset); bytes=\(chunk.uncompressedSize)")
                try Task.checkCancellation()
                Steam2ipaCrashLog.updateValidation(stage: "Verifying Steam depot chunks",
                    currentFile: entry.path, completedFiles: index, totalFiles: chunks.count)
            }
            let length = UInt64(chunk.uncompressedSize)
            guard chunk.sha.count == Int(CC_SHA1_DIGEST_LENGTH), length > 0,
                  chunk.offset <= entry.uncompressedSize,
                  length <= entry.uncompressedSize - chunk.offset else { continue }
            var context = CC_SHA1_CTX()
            CC_SHA1_Init(&context)
            var consumed: UInt64 = 0
            var valid = true
            while consumed < length {
                try Task.checkCancellation()
                let amount = Int(min(UInt64(bufferSize), length - consumed))
                var buffer = [UInt8](repeating: 0, count: amount)
                guard readFully(fd: fd, buffer: &buffer, count: amount,
                                offset: entry.dataOffset + chunk.offset + consumed) else {
                    let readError = errno
                    SteamLog.event(code: "ZIP-IO", severity: .error, message: "Short or failed read while hashing depot chunk",
                        details: "file=\(entry.path); chunk=\(index + 1); offset=\(entry.dataOffset + chunk.offset + consumed); requested=\(amount); errno=\(readError); error=\(String(cString: strerror(readError)))")
                    valid = false
                    break
                }
                buffer.withUnsafeBytes { _ = CC_SHA1_Update(&context, $0.baseAddress, CC_LONG(amount)) }
                consumed += UInt64(amount)
            }
            if valid {
                var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
                CC_SHA1_Final(&digest, &context)
                results[index] = Data(digest) == chunk.sha
            }
        }
        var crc: UInt32 = 0
        var offset: UInt64 = 0
        while offset < entry.compressedSize {
            try Task.checkCancellation()
            let amount = Int(min(UInt64(bufferSize), entry.compressedSize - offset))
            var buffer = [UInt8](repeating: 0, count: amount)
            guard readFully(fd: fd, buffer: &buffer, count: amount,
                            offset: entry.dataOffset + offset) else {
                throw SteamArchiveValidationError.malformed("truncated ZIP entry: \(entry.path)")
            }
            crc = buffer.withUnsafeBytes {
                UInt32(truncatingIfNeeded: crc32(uLong(crc), $0.bindMemory(to: Bytef.self).baseAddress, uInt(amount)))
            }
            offset += UInt64(amount)
        }
        guard crc == entry.crc32 else {
            SteamLog.event(code: "ZIP-CRC", severity: .error, message: "ZIP entry CRC mismatch",
                details: "file=\(entry.path); expected=\(entry.crc32); actual=\(crc)")
            return [Bool](repeating: false, count: chunks.count)
        }
        SteamLog.event(code: "ZIP-CRC", message: "ZIP entry CRC passed",
            details: "file=\(entry.path); crc=\(crc); chunksPassed=\(results.filter { $0 }.count); chunksTotal=\(results.count)")
        return results
    }
}
