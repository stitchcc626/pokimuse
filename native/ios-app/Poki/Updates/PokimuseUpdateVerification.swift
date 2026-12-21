import Foundation

// MARK: - URL policy

/// Only https URLs on the fixed release hosts are fetched: AtomGit, Gitee, GitHub and their
/// release-asset domains. Nothing from a release body, asset list or any other page can widen
/// this set.
enum PokimuseURLPolicy {
    /// Hosts owned by the three release sources.
    static let trustedHosts: Set<String> = [
        "atomgit.com",
        "gitee.com",
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "githubusercontent.com",
        "raw.githubusercontent.com",
    ]

    /// Base domains whose subdomains are also trusted (AtomGit API/CDN, Gitee API/attachments, GitHub API/CDN).
    private static let trustedBaseDomains: [String] = [
        "atomgit.com",
        "gitee.com",
        "github.com",
        "githubusercontent.com",
    ]

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url else { return false }
        guard url.scheme?.lowercased() == "https" else { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        // Credentials in a URL are never part of a release download.
        guard url.user == nil, url.password == nil else { return false }
        if trustedHosts.contains(host) { return true }
        for base in trustedBaseDomains where host.hasSuffix("." + base) { return true }
        return false
    }
}

// MARK: - SHA-256

/// A small streaming SHA-256 so verification runs the same on iOS and in the Linux logic tests
/// (CryptoKit is Apple-only).
struct PokimuseSHA256 {
    private var state: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    private var buffer: [UInt8] = []
    private var totalBytes: UInt64 = 0

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    mutating func update(data: Data) {
        totalBytes &+= UInt64(data.count)
        buffer.append(contentsOf: data)
        processFullBlocks()
    }

    mutating func finalize() -> [UInt8] {
        let bitLength = totalBytes &* 8
        buffer.append(0x80)
        while buffer.count % 64 != 56 { buffer.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            buffer.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }
        processFullBlocks()
        var out: [UInt8] = []
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8((word >> 24) & 0xff))
            out.append(UInt8((word >> 16) & 0xff))
            out.append(UInt8((word >> 8) & 0xff))
            out.append(UInt8(word & 0xff))
        }
        return out
    }

    private mutating func processFullBlocks() {
        var offset = 0
        while buffer.count - offset >= 64 {
            process(Array(buffer[offset..<(offset + 64)]))
            offset += 64
        }
        if offset > 0 { buffer.removeFirst(offset) }
    }

    private mutating func process(_ block: [UInt8]) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            w[i] = (UInt32(block[i * 4]) << 24) | (UInt32(block[i * 4 + 1]) << 16)
                | (UInt32(block[i * 4 + 2]) << 8) | UInt32(block[i * 4 + 3])
        }
        for i in 16..<64 {
            let s0 = Self.rotateRight(w[i - 15], 7) ^ Self.rotateRight(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = Self.rotateRight(w[i - 2], 17) ^ Self.rotateRight(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        for i in 0..<64 {
            let s1 = Self.rotateRight(e, 6) ^ Self.rotateRight(e, 11) ^ Self.rotateRight(e, 25)
            let ch = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ ch &+ Self.k[i] &+ w[i]
            let s0 = Self.rotateRight(a, 2) ^ Self.rotateRight(a, 13) ^ Self.rotateRight(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj
            h = g; g = f; f = e; e = d &+ temp1; d = c; c = b; b = a; a = temp1 &+ temp2
        }
        state[0] = state[0] &+ a; state[1] = state[1] &+ b; state[2] = state[2] &+ c; state[3] = state[3] &+ d
        state[4] = state[4] &+ e; state[5] = state[5] &+ f; state[6] = state[6] &+ g; state[7] = state[7] &+ h
    }

    @inline(__always) private static func rotateRight(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func hexDigest(of data: Data) -> String {
        var hasher = PokimuseSHA256()
        hasher.update(data: data)
        return hex(hasher.finalize())
    }

    static func hexDigest(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = PokimuseSHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }
}

// MARK: - Download verification

struct PokimuseDownloadExpectation: Equatable, Sendable {
    /// Every expected byte count (release asset size and/or BUILD-INFO size_bytes). All are enforced.
    let byteCounts: [Int64]
    /// Every expected SHA-256 digest (already normalized to 64 lowercase hex characters).
    let sha256Digests: [String]

    var primaryByteCount: Int64? { byteCounts.first }
    var primarySHA256: String? { sha256Digests.first }
    var isEmpty: Bool { byteCounts.isEmpty && sha256Digests.isEmpty }
    /// A size alone is not proof of integrity: at least one SHA-256 is mandatory.
    var hasSHA256: Bool { !sha256Digests.isEmpty }

    static let none = PokimuseDownloadExpectation(byteCounts: [], sha256Digests: [])

    /// Normalizes `sha256:<hex>`, uppercase hex and stray whitespace. Returns nil when the value is not a SHA-256.
    static func normalizedSHA256(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !text.isEmpty else { return nil }
        if text.hasPrefix("sha256:") { text = String(text.dropFirst("sha256:".count)) }
        guard text.count == 64, text.allSatisfy({ $0.isHexDigit }) else { return nil }
        return text
    }

    /// Builds the expectation from the same release+source: the asset's own declared size/digest
    /// plus the BUILD-INFO.json fetched for that release (never another source's manifest).
    static func make(asset: PokimuseReleaseAsset, buildInfo: PokimuseBuildInfo?) -> PokimuseDownloadExpectation {
        var sizes: [Int64] = []
        if let size = asset.size, size > 0 { sizes.append(size) }
        if let size = buildInfo?.sizeBytes, size > 0, !sizes.contains(size) { sizes.append(size) }
        var digests: [String] = []
        if let digest = normalizedSHA256(asset.digest), !digests.contains(digest) { digests.append(digest) }
        if let digest = normalizedSHA256(buildInfo?.sha256), !digests.contains(digest) { digests.append(digest) }
        return PokimuseDownloadExpectation(byteCounts: sizes, sha256Digests: digests)
    }
}

/// The single gate for starting or saving a download: there must be at least one trusted SHA-256
/// from the same release/source (the release asset's own `digest` or the same release's
/// `BUILD-INFO.json`). Missing verification data rejects the download.
enum PokimuseDownloadPolicy {
    static func expectation(
        asset: PokimuseReleaseAsset,
        buildInfo: PokimuseBuildInfo?
    ) throws -> PokimuseDownloadExpectation {
        let expectation = PokimuseDownloadExpectation.make(asset: asset, buildInfo: buildInfo)
        guard expectation.hasSHA256 else { throw PokimuseVerificationError.missingSHA256 }
        return expectation
    }
}

enum PokimuseVerificationError: Error, Equatable, LocalizedError {
    case unreadableFile
    case missingSHA256
    case sizeMismatch(expected: Int64, actual: Int64)
    case sha256Mismatch(expected: String, actual: String)
    case invalidExpectedDigest(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "安装包文件无法读取"
        case .missingSHA256:
            return "缺少校验信息：发布资产与同一来源的 BUILD-INFO.json 都没有提供有效的 SHA-256 摘要，已拒绝下载"
        case .sizeMismatch(let expected, let actual):
            return "安装包大小不匹配：期望 \(expected) 字节，实际 \(actual) 字节"
        case .sha256Mismatch(let expected, let actual):
            return "安装包 SHA-256 校验失败：期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…"
        case .invalidExpectedDigest(let raw):
            return "发布清单里的 SHA-256 摘要格式无效：\(raw)"
        }
    }
}

enum PokimuseFileVerifier {
    /// Verifies the downloaded temp file: every expected byte count and every expected SHA-256 digest
    /// must match. Returns the file's actual SHA-256 (lowercase hex) for the history metadata.
    @discardableResult
    static func verify(fileURL: URL, expecting expectation: PokimuseDownloadExpectation) throws -> String {
        // An empty expectation (no SHA-256) never passes, even when the file exists and its size matches.
        guard expectation.hasSHA256 else { throw PokimuseVerificationError.missingSHA256 }
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path) } catch { throw PokimuseVerificationError.unreadableFile }
        let actualSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        for expected in expectation.byteCounts where expected != actualSize {
            throw PokimuseVerificationError.sizeMismatch(expected: expected, actual: actualSize)
        }
        let digest: String
        do { digest = try PokimuseSHA256.hexDigest(ofFileAt: fileURL) } catch { throw PokimuseVerificationError.unreadableFile }
        for expected in expectation.sha256Digests {
            let normalized = expected.lowercased()
            guard normalized.count == 64, normalized.allSatisfy({ $0.isHexDigit }) else {
                throw PokimuseVerificationError.invalidExpectedDigest(expected)
            }
            if normalized != digest {
                throw PokimuseVerificationError.sha256Mismatch(expected: normalized, actual: digest)
            }
        }
        return digest
    }
}

// MARK: - Resume policy

/// Metadata saved beside URLSession resume data so a resume can be rejected when the server
/// no longer serves the same bytes.
struct PokimuseResumeRecord: Codable, Equatable, Sendable {
    let assetURL: String
    let fileName: String?
    let etag: String?
    let lastModified: String?
    let totalBytes: Int64?
    let bytesReceived: Int64
    let savedAt: Date
}

struct PokimuseProbeResult: Equatable, Sendable {
    let statusCode: Int
    let etag: String?
    let lastModified: String?
    let totalBytes: Int64?
    /// `true` when the server advertises `Accept-Ranges: bytes`, `false` for `none`, nil when it says nothing.
    let supportsRange: Bool?
}

enum PokimuseResumePolicy {
    /// A resume is only attempted when the server still supports ranges, the ETag/Last-Modified
    /// validators still match, and the total length is unchanged. Otherwise the file is fetched again.
    static func canResume(saved: PokimuseResumeRecord, probe: PokimuseProbeResult, resumeDataAvailable: Bool = true) -> Bool {
        guard resumeDataAvailable else { return false }
        guard (200..<400).contains(probe.statusCode) else { return false }
        if probe.supportsRange == false { return false }
        if let a = normalizedValidator(saved.etag), let b = normalizedValidator(probe.etag), a != b { return false }
        if let a = saved.lastModified?.trimmingCharacters(in: .whitespacesAndNewlines),
           let b = probe.lastModified?.trimmingCharacters(in: .whitespacesAndNewlines),
           !a.isEmpty, !b.isEmpty, a != b { return false }
        if let a = saved.totalBytes, a > 0, let b = probe.totalBytes, b > 0, a != b { return false }
        if saved.bytesReceived < 0 { return false }
        if saved.bytesReceived > 0, let total = probe.totalBytes, total > 0, saved.bytesReceived > total { return false }
        return true
    }

    /// ETags compare without surrounding quotes; weak/strong markers still distinguish.
    static func normalizedValidator(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unquoted = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return unquoted.isEmpty ? nil : unquoted
    }
}
