//
//  LinuxRootfsManager.swift
//  Poki
//
//  Installs, validates and resets the Alpine aarch64 rootfs used by the
//  in-process iSH kernel. Lives in Application Support (not Documents, which
//  is exposed to Files through UIFileSharingEnabled).
//
//  Reference: nanoMuse android/src/ios/iSH/RootfsManager.swift (ZIPArchive /
//  unzipFile / discardOldRootfs / didResetWhileBooted). Self-contained:
//  no app logging framework, no third-party dependencies; logs use NSLog("[PokiLinux] ...").
//

import Foundation
import Compression

/// Errors thrown while installing the rootfs.
enum LinuxRootfsError: Error, LocalizedError {
    case archiveNotFound
    case invalidArchive
    case corruptArchive(String)
    case unsupportedCompression(UInt16, String)
    case badEntryPath(String)
    /// A rootfs replacement was requested while the iSH kernel is booted; the
    /// mounted tree can only be replaced after an app relaunch.
    case kernelBusy

    var errorDescription: String? {
        switch self {
        case .archiveNotFound:
            return "alpine-rootfs.zip not found in bundle"
        case .invalidArchive:
            return "alpine-rootfs.zip does not contain data/ and meta.db"
        case .corruptArchive(let path):
            return "failed to extract zip entry: \(path)"
        case .unsupportedCompression(let method, let path):
            return "unsupported zip compression method \(method) for entry: \(path)"
        case .badEntryPath(let path):
            return "refusing unsafe zip entry path: \(path)"
        case .kernelBusy:
            return "Linux rootfs cannot be replaced while the kernel is running"
        }
    }
}

final class LinuxRootfsManager {
    static let shared = LinuxRootfsManager()

    /// Bump this whenever the bundled alpine-rootfs.zip changes. A mismatch
    /// between this constant and the `.rootfs-version` tag on disk triggers a
    /// move-aside and reinstall.
    static let rootfsVersion = "alpine-3.21.0-1"
    /// Guest architecture tag stored in `.arch`.
    static let currentArch = "aarch64"

    private static let rootfsDirectoryName = "LinuxRootfs"
    private static let installingPrefix = "LinuxRootfs.installing-"
    private static let brokenPrefix = ".linux-rootfs-broken-"
    private static let keptUserDataDirectoryName = "LinuxRootfsKeptData"
    private static let archivePrefix = "alpine-rootfs/"
    /// Guest directory and its ancestors that must exist in fakefs metadata
    /// before the iSH kernel mounts rootfs/meta.db.
    private static let workspaceGuestPath = "/var/poki/workspace"

    private let fileManager = FileManager.default
    /// Test override for `Application Support/Poki`; nil uses the app container.
    private let supportDirectoryOverride: URL?
    /// Guest-kernel boot state, injectable so the relaunch guards can be
    /// exercised without booting iSH.
    private let isKernelBooted: () -> Bool

    /// Set once `reset()` removed the rootfs directory while the iSH kernel was
    /// already booted. `ISHKernel` mounts its fakefs once per process and cannot
    /// be un-booted in-process, so after this point no command may run until the
    /// app is relaunched. Never cleared within a process lifetime.
    private(set) var didResetWhileBooted = false

    private init() {
        supportDirectoryOverride = nil
        isKernelBooted = { ISHKernel.shared.isBooted }
    }

    /// Test initializer: runs the manager against `supportDirectory` (a
    /// temporary directory) and lets the test decide whether the guest kernel
    /// counts as booted. Production code only uses `shared`.
    init(supportDirectory: URL, isKernelBooted: @escaping () -> Bool = { false }) {
        supportDirectoryOverride = supportDirectory
        self.isKernelBooted = isKernelBooted
    }

    // MARK: - Paths

    /// `Application Support/Poki`.
    private var supportDirectory: URL {
        if let supportDirectoryOverride { return supportDirectoryOverride }
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Poki", isDirectory: true)
    }

    /// `Application Support/Poki/LinuxRootfs`.
    var rootfsPath: URL {
        supportDirectory.appendingPathComponent(Self.rootfsDirectoryName, isDirectory: true)
    }

    /// `Application Support/Poki/LinuxRootfs/data`.
    var dataPath: URL {
        rootfsPath.appendingPathComponent("data", isDirectory: true)
    }

    private var metaDBPath: URL {
        rootfsPath.appendingPathComponent("meta.db")
    }

    private var archTagPath: URL {
        rootfsPath.appendingPathComponent(".arch")
    }

    private var versionTagPath: URL {
        rootfsPath.appendingPathComponent(".rootfs-version")
    }

    private var keptUserDataRoot: URL {
        supportDirectory
            .appendingPathComponent(Self.keptUserDataDirectoryName, isDirectory: true)
            .appendingPathComponent("root", isDirectory: true)
    }

    // MARK: - Validation

    /// Installed means: `data/` exists, `meta.db` exists, `.arch` == aarch64 and
    /// `.rootfs-version` == `LinuxRootfsManager.rootfsVersion`.
    var isInstalled: Bool {
        guard fileManager.fileExists(atPath: dataPath.path) else { return false }
        guard fileManager.fileExists(atPath: metaDBPath.path) else { return false }
        guard let arch = readTag(at: archTagPath), arch == Self.currentArch else { return false }
        guard let version = readTag(at: versionTagPath), version == Self.rootfsVersion else { return false }
        return true
    }

    private func readTag(at url: URL) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Short loggable reason why `isInstalled` is false.
    private var installationDiagnostic: String {
        if !fileManager.fileExists(atPath: dataPath.path) { return "data-dir-missing" }
        if !fileManager.fileExists(atPath: metaDBPath.path) { return "meta-db-missing" }
        if !fileManager.fileExists(atPath: archTagPath.path) { return "arch-file-missing" }
        if let arch = readTag(at: archTagPath) {
            if arch != Self.currentArch { return "arch-mismatch(found=\(arch) want=\(Self.currentArch))" }
        } else {
            return "arch-file-unreadable"
        }
        if !fileManager.fileExists(atPath: versionTagPath.path) { return "version-file-missing" }
        if let version = readTag(at: versionTagPath) {
            if version != Self.rootfsVersion { return "version-mismatch(found=\(version) want=\(Self.rootfsVersion))" }
        } else {
            return "version-file-unreadable"
        }
        return "unknown"
    }

    // MARK: - Install

    /// Installs the bundled rootfs when missing, incomplete or outdated.
    /// Idempotent: returns immediately when `isInstalled` is true.
    ///
    /// Order of operations:
    ///   1. extract the zip into `LinuxRootfs.installing-<ts>` (old rootfs is
    ///      left untouched if extraction fails),
    ///   2. write `.arch` and `.rootfs-version` inside the staging tree,
    ///   3. discard the old rootfs (delete, or move-aside to
    ///      `.linux-rootfs-broken-<ts>` if delete fails),
    ///   4. rename staging -> `LinuxRootfs` (same parent directory, atomic).
    func installIfNeeded() throws {
        if isInstalled {
            NSLog("[PokiLinux] rootfs already installed at %@ (version=%@)", rootfsPath.path, Self.rootfsVersion)
            repairFakefsMetadata()
            return
        }

        if isKernelBooted(), fileManager.fileExists(atPath: rootfsPath.path) {
            // The running kernel is mounted on this tree: replacing it would
            // leave the guest writing into an unlinked inode. Only a relaunch
            // can install a different rootfs safely.
            markRootfsMutationWhileBooted()
            NSLog("[PokiLinux] rootfs needs installation (%@) while the kernel is booted; deferring to next launch",
                  installationDiagnostic)
            throw LinuxRootfsError.kernelBusy
        }

        NSLog("[PokiLinux] rootfs missing or outdated (reason=%@) at %@ — installing",
              installationDiagnostic, rootfsPath.path)

        guard let archiveURL = Bundle.main.url(forResource: "alpine-rootfs", withExtension: "zip") else {
            NSLog("[PokiLinux] alpine-rootfs.zip not found in bundle")
            throw LinuxRootfsError.archiveNotFound
        }

        try ensureDirectory(supportDirectory)

        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let stagingURL = supportDirectory
            .appendingPathComponent("\(Self.installingPrefix)\(stamp)", isDirectory: true)
        if fileManager.fileExists(atPath: stagingURL.path) {
            try? fileManager.removeItem(at: stagingURL)
        }

        let started = Date()
        do {
            try ensureDirectory(stagingURL)
            excludeFromBackup(stagingURL)
            try unzipFile(at: archiveURL, to: stagingURL)

            let extractedData = stagingURL.appendingPathComponent("data", isDirectory: true)
            let extractedMeta = stagingURL.appendingPathComponent("meta.db")
            guard fileManager.fileExists(atPath: extractedData.path),
                  fileManager.fileExists(atPath: extractedMeta.path) else {
                throw LinuxRootfsError.invalidArchive
            }

            try Self.currentArch.write(to: stagingURL.appendingPathComponent(".arch"),
                                       atomically: true, encoding: .utf8)
            try Self.rootfsVersion.write(to: stagingURL.appendingPathComponent(".rootfs-version"),
                                         atomically: true, encoding: .utf8)
            excludeFromBackup(stagingURL)

            // The old tree is only removed once a complete replacement is on disk,
            // and guest /root is staged first: a version or architecture upgrade
            // must not silently drop the user's home directory.
            if fileManager.fileExists(atPath: rootfsPath.path) {
                try preserveGuestRootForReset()
                try discardExistingRootfs()
            }
            try fileManager.moveItem(at: stagingURL, to: rootfsPath)
            excludeFromBackup(rootfsPath)
            restoreKeptUserDataIfNeeded()
            repairFakefsMetadata()

            let seconds = Date().timeIntervalSince(started)
            NSLog("[PokiLinux] rootfs installed at %@ (version=%@ arch=%@, %.2fs)",
                  rootfsPath.path, Self.rootfsVersion, Self.currentArch, seconds)
        } catch {
            NSLog("[PokiLinux] rootfs install failed: %@", String(describing: error))
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
    }

    /// Deletes the current rootfs. With `keepUserData` the guest `/root` tree is
    /// copied to `Application Support/Poki/LinuxRootfsKeptData/root` before
    /// deletion and copied back into the next installed rootfs.
    func reset(keepUserData: Bool = false) throws {
        NSLog("[PokiLinux] reset requested — deleting %@", rootfsPath.path)

        // Set before anything is deleted: the kernel keeps its mount on the
        // removed tree, so the process must relaunch even if deletion fails.
        markRootfsMutationWhileBooted()
        if keepUserData {
            try preserveGuestRootForReset()
        } else {
            // An explicit "clear user data" must also drop a /root kept by an
            // earlier reset, or installIfNeeded would restore it into the new rootfs.
            try clearKeptUserData()
        }

        if fileManager.fileExists(atPath: rootfsPath.path) {
            try discardExistingRootfs()
            NSLog("[PokiLinux] rootfs removed from %@", rootfsPath.path)
        }

        NSLog("[PokiLinux] reset complete — installIfNeeded() will reinstall on next use")
    }

    /// Replaces the installed rootfs with a fresh extraction of the bundled
    /// alpine-rootfs.zip. Used when key guest files (for example /bin/sh or
    /// /bin/busybox) are proven corrupt in meta.db or on disk.
    ///
    /// With `keepUserData` the guest /root tree is preserved through the same
    /// kept-data staging used by reset(keepUserData:). Host session buckets
    /// (Application Support/Poki/LinuxSessions) live outside the rootfs and are
    /// never touched. When the kernel is already booted the fakefs mount cannot
    /// be replaced in-process, so this throws `kernelBusy` and marks the process
    /// for a relaunch instead of swapping the tree under the running guest.
    func reinstall(keepUserData: Bool = true) throws {
        NSLog("[PokiLinux] rootfs reinstall requested (keepUserData=%@)", keepUserData ? "yes" : "no")
        if isKernelBooted() {
            markRootfsMutationWhileBooted()
            NSLog("[PokiLinux] reinstall refused while the kernel is booted; reopen the app")
            throw LinuxRootfsError.kernelBusy
        }
        if keepUserData {
            try preserveGuestRootForReset()
        } else {
            try clearKeptUserData()
        }
        if fileManager.fileExists(atPath: rootfsPath.path) {
            try discardExistingRootfs()
        }
        try installIfNeeded()
    }

    /// Copies guest /root into the kept-data staging directory before the
    /// rootfs is removed. Shared by reset(keepUserData:), reinstall() and the
    /// automatic version/architecture upgrade in installIfNeeded().
    ///
    /// Without a guest /root there is nothing newer to stage, and an existing
    /// staging copy is left untouched: it is the only remaining copy of the
    /// user's data (reset(keepUserData:false) clears it explicitly).
    func preserveGuestRootForReset() throws {
        let userRoot = dataPath.appendingPathComponent("root", isDirectory: true)
        let keptParent = keptUserDataRoot.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: userRoot.path) else {
            NSLog("[PokiLinux] no guest /root to preserve; kept-data staging left unchanged")
            return
        }
        if fileManager.fileExists(atPath: keptParent.path) {
            try fileManager.removeItem(at: keptParent)
        }
        try ensureDirectory(keptParent)
        try fileManager.copyItem(at: userRoot, to: keptUserDataRoot)
        NSLog("[PokiLinux] kept guest /root at %@", keptUserDataRoot.path)
    }

    /// Deletes the kept guest /root staging directory: after this no install
    /// can bring an old /root back into a fresh rootfs.
    private func clearKeptUserData() throws {
        let keptParent = keptUserDataRoot.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: keptParent.path) else { return }
        try fileManager.removeItem(at: keptParent)
        NSLog("[PokiLinux] cleared kept guest /root at %@", keptParent.path)
    }

    // MARK: - Kernel boot guard

    /// Records, *before* anything is deleted, that the rootfs is changing under
    /// a booted guest kernel. `ISHKernel` mounts its fakefs once per process, so
    /// the flag is never cleared within a process lifetime.
    private func markRootfsMutationWhileBooted() {
        guard isKernelBooted(), !didResetWhileBooted else { return }
        didResetWhileBooted = true
        NSLog("[PokiLinux] rootfs mutation while the guest kernel is booted; Linux disabled until app relaunch")
    }

    // MARK: - Old rootfs disposal

    /// Removes the rootfs directory. If a recursive delete fails (e.g. a path
    /// nested past PATH_MAX makes traversal fail), moves the tree aside with
    /// rename(2) to `.linux-rootfs-broken-<ts>` so installation can continue,
    /// then makes a best-effort attempt to reclaim every stranded tree.
    private func discardExistingRootfs() throws {
        do {
            try fileManager.removeItem(at: rootfsPath)
            return
        } catch {
            NSLog("[PokiLinux] delete failed for %@ (%@); falling back to move-aside",
                  rootfsPath.path, String(describing: error))
        }

        let parent = rootfsPath.deletingLastPathComponent()
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let asideURL = parent.appendingPathComponent("\(Self.brokenPrefix)\(stamp)", isDirectory: true)
        do {
            try fileManager.moveItem(at: rootfsPath, to: asideURL)
            NSLog("[PokiLinux] moved undeletable rootfs aside to %@", asideURL.lastPathComponent)
        } catch {
            NSLog("[PokiLinux] move-aside also failed: %@", String(describing: error))
            throw error
        }

        reclaimStrandedRootfs(in: parent)
    }

    /// Best-effort cleanup of every `.linux-rootfs-broken-*` tree.
    private func reclaimStrandedRootfs(in parent: URL) {
        let names = (try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(Self.brokenPrefix) {
            let stranded = parent.appendingPathComponent(name, isDirectory: true)
            if (try? fileManager.removeItem(at: stranded)) != nil {
                NSLog("[PokiLinux] reclaimed stranded rootfs %@", name)
            } else {
                NSLog("[PokiLinux] could not reclaim stranded rootfs %@; left on disk", name)
            }
        }
    }

    // MARK: - Kept user data

    /// Copies kept guest /root into a freshly installed rootfs and drops the
    /// staging copy. Called by installIfNeeded() once the new tree is in place.
    func restoreKeptUserDataIfNeeded() {
        guard fileManager.fileExists(atPath: keptUserDataRoot.path) else { return }
        let installedRoot = dataPath.appendingPathComponent("root", isDirectory: true)
        do {
            if fileManager.fileExists(atPath: installedRoot.path) {
                try fileManager.removeItem(at: installedRoot)
            }
            try fileManager.copyItem(at: keptUserDataRoot, to: installedRoot)
            try fileManager.removeItem(at: keptUserDataRoot.deletingLastPathComponent())
            NSLog("[PokiLinux] restored kept guest /root into fresh rootfs")
        } catch {
            NSLog("[PokiLinux] could not restore kept guest /root: %@", String(describing: error))
        }
    }

    // MARK: - Helpers

    /// Runs the fakefs metadata self-check before the iSH kernel opens
    /// rootfs/meta.db. Safe to call on every prepare (including the
    /// already-installed early return and right after a fresh install or
    /// restore); meta.db problems are logged and never block boot.
    ///
    /// The repair bootstraps /var, /var/poki, workspace and bucket records
    /// through transactional metadata helpers. A broken workspace record is
    /// quarantined by moving its host data tree under rootfs/data first and
    /// then renaming its paths rows, so existing child rows, inodes and files
    /// are preserved; only a truly empty quarantine is cleaned.
    ///
    /// Runtime guest mkdir/rename/delete stay outside this guarantee: the iSH
    /// libfakefs implementation is a vendored binary without source, so those
    /// operations cannot be made transactional with meta.db in the C layer.
    /// The shell prelude command guard is heuristic only, not a security
    /// boundary; the next boot's self-check repairs any resulting bad records.
    private func repairFakefsMetadata() {
        _ = LinuxFakefsMetadata.repairWorkspace(
            rootfsPath: rootfsPath,
            workspacePath: Self.workspaceGuestPath)
    }

    private func ensureDirectory(_ url: URL) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
    }

    private func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try target.setResourceValues(values)
        } catch {
            NSLog("[PokiLinux] could not exclude %@ from backup: %@", url.path, String(describing: error))
        }
    }

    // MARK: - Minimal ZIP reader

    /// Extracts every entry of the rootfs zip into `destinationURL`.
    /// The archive's leading `alpine-rootfs/` directory (when present) is
    /// stripped so the destination root directly contains `data/` and `meta.db`.
    private func unzipFile(at sourceURL: URL, to destinationURL: URL) throws {
        guard let archive = LinuxZIPArchive(url: sourceURL) else {
            throw LinuxRootfsError.invalidArchive
        }

        let prefix = Self.archivePrefix
        var extractedFiles = 0
        var extractedDirs = 0

        for entry in archive.entries {
            var relativePath = entry.path
            if relativePath.hasPrefix(prefix) {
                relativePath = String(relativePath.dropFirst(prefix.count))
            }
            guard !relativePath.isEmpty else { continue }

            let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
            if relativePath.hasPrefix("/") || components.contains("..") {
                throw LinuxRootfsError.badEntryPath(entry.path)
            }

            let entryURL = destinationURL.appendingPathComponent(relativePath)
            let parent = entryURL.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }

            if entry.isDirectory {
                try fileManager.createDirectory(at: entryURL, withIntermediateDirectories: true)
                extractedDirs += 1
            } else {
                guard let data = try archive.extractData(for: entry) else {
                    throw LinuxRootfsError.corruptArchive(entry.path)
                }
                try data.write(to: entryURL)
                extractedFiles += 1
            }
        }

        NSLog("[PokiLinux] unzipped %@ -> %@ (%ld files, %ld dirs)",
              sourceURL.lastPathComponent, destinationURL.path,
              extractedFiles, extractedDirs)
    }
}

// MARK: - ZIPArchive

/// Minimal ZIP reader for the bundled rootfs archive.
/// Supports stored (method 0) and deflate (method 8) entries, 32-bit offsets.
/// All multi-byte reads go through byte-wise helpers so unaligned access is safe.
private final class LinuxZIPArchive {
    struct Entry {
        let path: String
        let isDirectory: Bool
        let compressedSize: Int
        let uncompressedSize: Int
        let compressionMethod: UInt16
        let localHeaderOffset: UInt64
    }

    private let fileHandle: FileHandle
    private(set) var entries: [Entry] = []

    init?(url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        self.fileHandle = handle
        do {
            try parseZipFile()
        } catch {
            NSLog("[PokiLinux] zip parse error: %@", String(describing: error))
            try? handle.close()
            return nil
        }
    }

    deinit {
        try? fileHandle.close()
    }

    // MARK: Little-endian helpers

    private func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    // MARK: Parsing

    private func parseZipFile() throws {
        fileHandle.seekToEndOfFile()
        let fileSize = fileHandle.offsetInFile
        guard fileSize >= 22 else {
            throw NSError(domain: "LinuxZIPArchive", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ZIP too small"])
        }

        let searchSize: UInt64 = Swift.min(fileSize, 65557)
        fileHandle.seek(toFileOffset: fileSize - searchSize)
        let searchData = fileHandle.readDataToEndOfFile()

        guard let eocdOffset = findEOCD(in: searchData) else {
            throw NSError(domain: "LinuxZIPArchive", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "End of central directory not found"])
        }

        let eocdStart = Int(fileSize - searchSize) + eocdOffset
        fileHandle.seek(toFileOffset: UInt64(eocdStart))
        let eocdData = fileHandle.readData(ofLength: 22)
        guard eocdData.count == 22 else {
            throw NSError(domain: "LinuxZIPArchive", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Truncated central directory"])
        }

        let totalEntries = Int(readUInt16(eocdData, at: 10))
        let centralDirOffset = UInt64(readUInt32(eocdData, at: 16))
        guard totalEntries != 0xFFFF, centralDirOffset != 0xFFFFFFFF else {
            throw NSError(domain: "LinuxZIPArchive", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "ZIP64 archives are not supported"])
        }

        fileHandle.seek(toFileOffset: centralDirOffset)
        entries.reserveCapacity(totalEntries)
        for _ in 0..<totalEntries {
            guard let entry = readCentralDirectoryEntry() else { break }
            entries.append(entry)
        }
    }

    private func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let signature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        var i = data.count - 22
        while i >= 0 {
            if data[i] == signature[0] && data[i + 1] == signature[1]
                && data[i + 2] == signature[2] && data[i + 3] == signature[3] {
                return i
            }
            i -= 1
        }
        return nil
    }

    private func readCentralDirectoryEntry() -> Entry? {
        let headerData = fileHandle.readData(ofLength: 46)
        guard headerData.count == 46, readUInt32(headerData, at: 0) == 0x02014B50 else { return nil }

        let compressionMethod = readUInt16(headerData, at: 10)
        let compressedSize = readUInt32(headerData, at: 20)
        let uncompressedSize = readUInt32(headerData, at: 24)
        let fileNameLength = readUInt16(headerData, at: 28)
        let extraLength = readUInt16(headerData, at: 30)
        let commentLength = readUInt16(headerData, at: 32)
        let localHeaderOffset = readUInt32(headerData, at: 42)

        let fileNameData = fileHandle.readData(ofLength: Int(fileNameLength))
        guard fileNameData.count == Int(fileNameLength) else { return nil }
        let fileName = String(data: fileNameData, encoding: .utf8) ?? ""

        fileHandle.seek(toFileOffset: fileHandle.offsetInFile + UInt64(extraLength + commentLength))

        return Entry(
            path: fileName,
            isDirectory: fileName.hasSuffix("/"),
            compressedSize: Int(compressedSize),
            uncompressedSize: Int(uncompressedSize),
            compressionMethod: compressionMethod,
            localHeaderOffset: UInt64(localHeaderOffset)
        )
    }

    // MARK: Extraction

    func extractData(for entry: Entry) throws -> Data? {
        fileHandle.seek(toFileOffset: entry.localHeaderOffset)
        let localHeader = fileHandle.readData(ofLength: 30)
        guard localHeader.count == 30, readUInt32(localHeader, at: 0) == 0x04034B50 else {
            return nil
        }

        let fileNameLength = readUInt16(localHeader, at: 26)
        let extraLength = readUInt16(localHeader, at: 28)
        fileHandle.seek(toFileOffset: fileHandle.offsetInFile + UInt64(fileNameLength + extraLength))

        let compressedData = fileHandle.readData(ofLength: entry.compressedSize)
        guard compressedData.count == entry.compressedSize else {
            throw LinuxRootfsError.corruptArchive(entry.path)
        }

        switch entry.compressionMethod {
        case 0:
            return compressedData
        case 8:
            guard let data = decompressDeflate(compressedData, expectedSize: entry.uncompressedSize) else {
                throw LinuxRootfsError.corruptArchive(entry.path)
            }
            return data
        default:
            throw LinuxRootfsError.unsupportedCompression(entry.compressionMethod, entry.path)
        }
    }

    /// Inflates a raw DEFLATE stream (ZIP method 8) using the Compression
    /// framework. COMPRESSION_ZLIB operates on raw DEFLATE data, which is
    /// exactly what ZIP stores.
    private func decompressDeflate(_ data: Data, expectedSize: Int) -> Data? {
        guard expectedSize > 0 else { return Data() }
        var decompressed = Data(count: expectedSize)
        let result = decompressed.withUnsafeMutableBytes { destPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                guard let destBase = destPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcBase = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_decode_buffer(
                    destBase,
                    expectedSize,
                    srcBase,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard result > 0 else { return nil }
        decompressed.count = result
        return decompressed
    }
}
