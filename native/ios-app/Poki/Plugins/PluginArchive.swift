import Foundation

/// One file entry of an imported plugin ZIP, as read from its central directory. Entries are read
/// in memory only: nothing is ever extracted to a path, so entry names never become file paths.
/// They are still validated so a Zip Slip or symlink archive is rejected outright instead of trusted.
struct PluginArchiveEntry: Equatable {
    let path: String
    let method: UInt16
    let flags: UInt16
    let crc32: UInt32
    let compressedSize: Int
    let uncompressedSize: Int
    let localHeaderOffset: Int
    let externalAttributes: UInt32

    var isDirectory: Bool { path.hasSuffix("/") }
    var components: [String] { path.split(separator: "/").map(String.init) }
}

/// Read-only ZIP parsing with strict validation. Only stored and DEFLATE entries are accepted;
/// encrypted, multi-disk and ZIP64 archives are rejected, as are traversal names, absolute paths,
/// backslashes, symbolic links and duplicate entries. Counts and sizes are checked before any
/// entry is decoded.
enum PluginArchive {
    private static let localizedSignature: UInt32 = 0x04034b50
    private static let centralSignature: UInt32 = 0x02014b50
    private static let endSignature: UInt32 = 0x06054b50

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    static func entries(in data: Data) throws -> [PluginArchiveEntry] {
        guard data.count <= PluginLimits.archiveBytes else { throw PluginPackageError.fileTooLarge(limit: PluginLimits.archiveBytes) }
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw PluginPackageError.archiveCorrupt("it is too short to be a ZIP archive.") }

        // The end-of-central-directory record must end exactly at the end of the file (its comment
        // included); scanning is bounded to the largest record a ZIP can have.
        let earliest = max(0, bytes.count - 22 - 0xFFFF)
        var end: Int?
        var candidate = bytes.count - 22
        while candidate >= earliest {
            if u32(bytes, candidate) == endSignature, candidate + 22 + Int(u16(bytes, candidate + 20)) == bytes.count {
                end = candidate
                break
            }
            candidate -= 1
        }
        guard let end else { throw PluginPackageError.archiveCorrupt("it has no end-of-central-directory record.") }

        let diskNumber = u16(bytes, end + 4)
        let centralDisk = u16(bytes, end + 6)
        let entriesOnDisk = u16(bytes, end + 8)
        let totalEntries = u16(bytes, end + 10)
        let centralSize = u32(bytes, end + 12)
        let centralOffset = u32(bytes, end + 16)
        guard diskNumber == 0, centralDisk == 0, entriesOnDisk == totalEntries else {
            throw PluginPackageError.archiveUnsupported("multi-disk archives are not supported.")
        }
        guard totalEntries != 0xFFFF, centralSize != 0xFFFFFFFF, centralOffset != 0xFFFFFFFF else {
            throw PluginPackageError.archiveUnsupported("ZIP64 archives are not supported.")
        }
        guard Int(totalEntries) <= PluginLimits.archiveEntries else {
            throw PluginPackageError.archiveTooManyEntries(limit: PluginLimits.archiveEntries)
        }
        let directoryStart = Int(centralOffset)
        let directorySize = Int(centralSize)
        guard directoryStart <= end, directorySize <= end - directoryStart else {
            throw PluginPackageError.archiveCorrupt("the central directory does not fit inside the archive.")
        }
        let directoryEnd = directoryStart + directorySize

        var position = directoryStart
        var totalUncompressed = 0
        var seen = Set<String>()
        var result: [PluginArchiveEntry] = []

        for _ in 0..<Int(totalEntries) {
            guard position + 46 <= directoryEnd, u32(bytes, position) == centralSignature else {
                throw PluginPackageError.archiveCorrupt("an entry header in the central directory is missing.")
            }
            let flags = u16(bytes, position + 8)
            let method = u16(bytes, position + 10)
            let crc = u32(bytes, position + 16)
            let compressedSize = u32(bytes, position + 20)
            let uncompressedSize = u32(bytes, position + 24)
            let nameLength = Int(u16(bytes, position + 28))
            let extraLength = Int(u16(bytes, position + 30))
            let commentLength = Int(u16(bytes, position + 32))
            let startDisk = u16(bytes, position + 34)
            let externalAttributes = u32(bytes, position + 38)
            let localOffset = u32(bytes, position + 42)
            let next = position + 46 + nameLength + extraLength + commentLength
            guard next <= directoryEnd else { throw PluginPackageError.archiveCorrupt("an entry header extends past the central directory.") }
            guard nameLength > 0, nameLength <= PluginLimits.archiveEntryNameBytes else {
                throw PluginPackageError.archiveUnsafePath("an entry has an empty or too-long name.")
            }
            let rawName = Data(bytes[(position + 46)..<(position + 46 + nameLength)])
            let path = try validatedPath(rawName, utf8: flags & 0x0800 != 0)
            position = next

            guard startDisk == 0 else { throw PluginPackageError.archiveUnsupported("multi-disk archives are not supported.") }
            guard compressedSize != 0xFFFFFFFF, uncompressedSize != 0xFFFFFFFF, localOffset != 0xFFFFFFFF else {
                throw PluginPackageError.archiveUnsupported("ZIP64 archives are not supported.")
            }
            guard flags & 0x0001 == 0, flags & 0x0040 == 0 else {
                throw PluginPackageError.archiveUnsupported("encrypted archives are not supported.")
            }
            guard method == 0 || method == 8 else { throw PluginPackageError.archiveUnsupportedCompression(Int(method)) }

            // Unix file type bits live in the high 16 bits of the external attributes.
            let mode = UInt16((externalAttributes >> 16) & 0xFFFF)
            let fileType = mode & 0o170000
            if fileType == 0o120000 { throw PluginPackageError.archiveSymbolicLink(path) }
            guard fileType == 0 || fileType == 0o100000 || fileType == 0o040000 else {
                throw PluginPackageError.archiveUnsupported("the entry “\(path)” is not a regular file or folder.")
            }

            let size = Int(uncompressedSize)
            guard size <= PluginLimits.archiveUncompressedBytes else {
                throw PluginPackageError.archiveTooLarge(limit: PluginLimits.archiveUncompressedBytes)
            }
            let remaining = PluginLimits.archiveUncompressedBytes - totalUncompressed
            guard size <= remaining else { throw PluginPackageError.archiveTooLarge(limit: PluginLimits.archiveUncompressedBytes) }
            totalUncompressed += size

            if path.hasSuffix("/") {
                guard uncompressedSize == 0, compressedSize == 0, fileType != 0o100000 else {
                    throw PluginPackageError.archiveCorrupt("a folder entry carries data.")
                }
                continue
            }
            guard fileType != 0o040000 else { throw PluginPackageError.archiveCorrupt("a folder entry is missing its trailing slash.") }
            guard let offset = Int(exactly: localOffset), offset >= 0, offset < directoryStart, offset + 30 <= directoryStart else {
                throw PluginPackageError.archiveCorrupt("an entry points outside the archive's local data.")
            }
            guard Int(compressedSize) <= directoryStart - offset - 30 else {
                throw PluginPackageError.archiveCorrupt("an entry's compressed data extends past the archive.")
            }
            guard seen.insert(path.lowercased()).inserted else { throw PluginPackageError.archiveDuplicateEntry(path) }

            result.append(PluginArchiveEntry(path: path, method: method, flags: flags, crc32: crc,
                                             compressedSize: Int(compressedSize), uncompressedSize: size,
                                             localHeaderOffset: offset, externalAttributes: externalAttributes))
        }
        guard position == directoryEnd else {
            throw PluginPackageError.archiveCorrupt("the central directory size does not match its entries.")
        }
        return result
    }

    /// Accepts only relative names made of plain path components: no absolute path, drive prefix,
    /// backslash, NUL or control character, and no "." or ".." component.
    private static func validatedPath(_ rawName: Data, utf8: Bool) throws -> String {
        let decoded: String
        if utf8 {
            guard let text = String(data: rawName, encoding: .utf8) else { throw PluginPackageError.archiveCorrupt("an entry name is not UTF-8.") }
            decoded = text
        } else if let text = String(data: rawName, encoding: .utf8) ?? String(data: rawName, encoding: .isoLatin1) {
            decoded = text
        } else {
            throw PluginPackageError.archiveCorrupt("an entry name cannot be decoded.")
        }
        guard !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw PluginPackageError.archiveUnsafePath(decoded)
        }
        let name = decoded.replacingOccurrences(of: "\\", with: "/")
        guard !name.hasPrefix("/") else { throw PluginPackageError.archiveUnsafePath(decoded) }
        if name.count >= 2 {
            let second = name[name.index(after: name.startIndex)]
            if second == ":" { throw PluginPackageError.archiveUnsafePath(decoded) }
        }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            if part.isEmpty {
                if name.hasSuffix("/"), index == parts.count - 1 { continue }
                throw PluginPackageError.archiveUnsafePath(decoded)
            }
            if part == "." || part == ".." { throw PluginPackageError.archiveUnsafePath(decoded) }
        }
        guard name != "/", !name.hasSuffix("//") else { throw PluginPackageError.archiveUnsafePath(decoded) }
        return name
    }

    /// Reads one entry's bytes in memory, after checking its local header and decoding it within
    /// `limit` bytes. The CRC-32 from the central directory must match.
    static func extract(_ entry: PluginArchiveEntry, from data: Data, limit: Int) throws -> Data {
        guard entry.uncompressedSize <= limit else { throw PluginPackageError.fileTooLarge(limit: limit) }
        let bytes = [UInt8](data)
        let offset = entry.localHeaderOffset
        guard offset >= 0, offset + 30 <= bytes.count, u32(bytes, offset) == localizedSignature else {
            throw PluginPackageError.archiveCorrupt("an entry's local header is missing.")
        }
        let flags = u16(bytes, offset + 6)
        let method = u16(bytes, offset + 8)
        let nameLength = Int(u16(bytes, offset + 26))
        let extraLength = Int(u16(bytes, offset + 28))
        guard flags == entry.flags, method == entry.method else {
            throw PluginPackageError.archiveCorrupt("an entry's local header disagrees with the central directory.")
        }
        let start = offset + 30 + nameLength + extraLength
        guard start <= bytes.count, entry.compressedSize <= bytes.count - start else {
            throw PluginPackageError.archiveCorrupt("an entry's data extends past the archive.")
        }
        let compressed = Data(bytes[start..<(start + entry.compressedSize)])
        let output: Data
        if entry.method == 0 {
            guard entry.compressedSize == entry.uncompressedSize else {
                throw PluginPackageError.archiveCorrupt("a stored entry has inconsistent sizes.")
            }
            output = compressed
        } else {
            do {
                output = try PluginInflate.inflate(compressed, expectedSize: entry.uncompressedSize, limit: limit)
            } catch {
                throw PluginPackageError.archiveCorrupt("an entry could not be decompressed within its declared size.")
            }
        }
        guard output.count == entry.uncompressedSize else {
            throw PluginPackageError.archiveCorrupt("an entry's size does not match its header.")
        }
        guard crc32(output) == entry.crc32 else {
            throw PluginPackageError.archiveCorrupt("an entry failed its checksum.")
        }
        return output
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value & 1) != 0 ? (0xEDB88320 ^ (value >> 1)) : (value >> 1) }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var value: UInt32 = 0xFFFFFFFF
        for byte in data { value = crcTable[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
        return value ^ 0xFFFFFFFF
    }
}

/// Turns the bytes of an imported file (a JSON manifest or a ZIP package) into a normalized
/// manifest. This is the only entry point import uses, and it never touches the file system.
enum PluginPackageReader {
    static func read(data: Data, fileName: String) throws -> PluginManifest {
        guard data.count <= PluginLimits.archiveBytes else { throw PluginPackageError.fileTooLarge(limit: PluginLimits.archiveBytes) }
        let fileExtension = (fileName as NSString).pathExtension.lowercased()
        let prefix = [UInt8](data.prefix(4))
        let zipMagic = prefix.count >= 4 && prefix[0] == 0x50 && prefix[1] == 0x4B
            && (prefix[2] == 0x03 || prefix[2] == 0x05 || prefix[2] == 0x07)
            && (prefix[3] == 0x04 || prefix[3] == 0x06 || prefix[3] == 0x08)
        if zipMagic || fileExtension == "zip" {
            guard zipMagic else { throw PluginPackageError.archiveCorrupt("the file is not a ZIP archive.") }
            return try readArchive(data)
        }
        if fileExtension == "json" {
            guard data.count <= PluginLimits.manifestBytes else { throw PluginPackageError.fileTooLarge(limit: PluginLimits.manifestBytes) }
            return try PluginManifest.decoded(from: data)
        }
        throw PluginPackageError.unsupportedFileType(fileName)
    }

    private static func isMetadata(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return parts.contains("__MACOSX") || parts.last == ".DS_Store"
    }

    private static func readArchive(_ data: Data) throws -> PluginManifest {
        let files = try PluginArchive.entries(in: data).filter { !$0.isDirectory }
        let manifests = files.filter { entry in
            guard !isMetadata(entry.path), let last = entry.components.last?.lowercased() else { return false }
            return last == "plugin.json" || last == "manifest.json"
        }
        // A manifest lives at the root or inside one top-level folder.
        let root = manifests.filter { $0.components.count == 1 }
        let wrapped = manifests.filter { $0.components.count == 2 }
        let pool = !root.isEmpty ? root : wrapped
        guard !pool.isEmpty else { throw PluginPackageError.archiveManifestMissing }
        // Duplicate paths were rejected already, so a depth can only hold plugin.json and/or
        // manifest.json; prefer plugin.json. More than one folder at depth one is ambiguous.
        let preferred = pool.filter { $0.components.last?.lowercased() == "plugin.json" }
        let chosen: PluginArchiveEntry
        if preferred.count == 1 {
            chosen = preferred[0]
        } else if preferred.isEmpty, pool.count == 1 {
            chosen = pool[0]
        } else {
            throw PluginPackageError.archiveManifestAmbiguous
        }

        guard chosen.uncompressedSize <= PluginLimits.manifestBytes else {
            throw PluginPackageError.fileTooLarge(limit: PluginLimits.manifestBytes)
        }
        let manifestData = try PluginArchive.extract(chosen, from: data, limit: PluginLimits.manifestBytes)
        let folder = chosen.components.dropLast().joined(separator: "/")
        let promptPath = (folder.isEmpty ? "" : folder + "/") + "prompt.md"
        var promptFile: String?
        if let promptEntry = files.first(where: { $0.path.lowercased() == promptPath.lowercased() }) {
            guard promptEntry.uncompressedSize <= PluginLimits.promptFileBytes else {
                throw PluginPackageError.fieldTooLong(field: "prompt.md", limit: PluginLimits.promptFileBytes)
            }
            let promptData = try PluginArchive.extract(promptEntry, from: data, limit: PluginLimits.promptFileBytes)
            guard let text = PluginText.utf8(promptData) else { throw PluginPackageError.invalidManifest("prompt.md must be UTF-8 text.") }
            promptFile = text
        }
        return try PluginManifest.decoded(from: manifestData, fallbackPrompt: promptFile)
    }
}
