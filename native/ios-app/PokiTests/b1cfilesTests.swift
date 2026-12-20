// b1cfilesTests.swift — pokimuse
// GA-015 regression tests for the session file index: each source's confined roots are
// canonicalized once per operation instead of once per file, a batch of share URLs resolves in
// one pass, batch recording keeps its in-place update semantics, and canonical paths stay
// correct after the incremental-prefix rewrite.
import XCTest
@testable import Poki

final class B1CFilesTests: XCTestCase {
    /// Counts the symlink lookups canonicalization performs: one per path component per walk.
    private final class CountingFileManager: FileManager, @unchecked Sendable {
        private(set) var symlinkLookups = 0
        func reset() { symlinkLookups = 0 }
        override func destinationOfSymbolicLink(atPath path: String) throws -> String {
            symlinkLookups += 1
            return try super.destinationOfSymbolicLink(atPath: path)
        }
    }

    private let fm = FileManager.default
    private var base: URL!
    private var sessionsRoot: URL!
    private var documents: URL!
    private var indexURL: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("b1cfiles-\(UUID().uuidString)", isDirectory: true)
        sessionsRoot = base.appendingPathComponent("Poki/LinuxSessions", isDirectory: true)
        documents = base.appendingPathComponent("Documents", isDirectory: true)
        indexURL = base.appendingPathComponent("PokiMuse/SessionFiles/index.json")
        for directory in [sessionsRoot!, documents!] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let base { try? fm.removeItem(at: base) }
    }

    private func write(_ text: String, to url: URL) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    private func makeRegistry(fileManager: FileManager = .default,
                              workspaceRoots: [URL] = []) -> SessionFileRegistry {
        SessionFileRegistry(
            indexURL: indexURL,
            workspaceRoots: workspaceRoots,
            sessionWorkspacesRoot: sessionsRoot,
            visibleRoots: [documents],
            fileManager: fileManager
        )
    }

    private func makeWorkspace(_ session: String) throws -> URL {
        let workspace = sessionsRoot
            .appendingPathComponent(session, isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        return workspace
    }

    // MARK: - GA-015: roots are resolved once per operation

    func testSafeURLsResolvesSessionRootsOnceForTheWholeBatch() throws {
        for index in 0..<24 { _ = try makeWorkspace("sess-\(index)") }
        let workspace = try makeWorkspace("sess-0")
        var files: [URL] = []
        for index in 0..<40 {
            files.append(try write("x", to: workspace.appendingPathComponent("f\(index).txt")))
        }
        let counting = CountingFileManager()
        let registry = makeRegistry(fileManager: counting)
        let entries = registry.record(sessionID: "sess-0", paths: files.map(\.path), source: .muse)
        XCTAssertEqual(entries.count, files.count)

        counting.reset()
        let urls = registry.safeURLs(for: entries)
        XCTAssertEqual(urls.count, files.count)
        // One pass over the 24 workspaces plus one walk per file; resolving the roots per file
        // would cost roughly 24 times as many symlink lookups.
        XCTAssertLessThan(counting.symlinkLookups, 3000,
                          "the session roots are canonicalized once per batch, not once per file")
    }

    func testRecordBatchResolvesRootsOnce() throws {
        for index in 0..<24 { _ = try makeWorkspace("sess-\(index)") }
        let workspace = try makeWorkspace("sess-0")
        var paths: [String] = []
        for index in 0..<40 {
            paths.append(try write("x", to: workspace.appendingPathComponent("r\(index).txt")).path)
        }
        let counting = CountingFileManager()
        let registry = makeRegistry(fileManager: counting)
        counting.reset()
        XCTAssertEqual(registry.record(sessionID: "sess-0", paths: paths, source: .muse).count, paths.count)
        XCTAssertLessThan(counting.symlinkLookups, 3000,
                          "recording a batch resolves the session roots once")
    }

    // MARK: - GA-015: batch share URLs keep the per-entry rules

    func testSafeURLsMatchesThePerEntryURLAndSkipsUnsafeEntries() throws {
        let workspace = try makeWorkspace("s-a")
        let museFile = try write("m", to: workspace.appendingPathComponent("m.txt"))
        let docFile = try write("d", to: documents.appendingPathComponent("d.txt"))
        let outside = try write("o", to: base.appendingPathComponent("Outside/o.txt"))
        let registry = makeRegistry()
        let entries = registry.record(sessionID: "s-a", paths: [museFile.path], source: .muse)
            + registry.record(sessionID: "s-a", paths: [docFile.path], source: .poki)
        XCTAssertEqual(entries.count, 2)

        let urls = registry.safeURLs(for: entries)
        for entry in entries {
            XCTAssertEqual(urls[entry.id], registry.safeURL(for: entry))
        }

        let forged = SessionFileEntry(sessionID: "s-a", path: outside.path, name: "o.txt", source: .muse,
                                      size: 1, modifiedAt: Date(), addedAt: Date())
        XCTAssertNil(registry.safeURL(for: forged))
        XCTAssertNil(registry.safeURLs(for: [forged])[forged.id])
    }

    // MARK: - GA-015: batch recording still updates in place

    func testRecordBatchUpdatesInPlaceWithoutDuplicates() throws {
        let workspace = try makeWorkspace("s")
        let first = try write("one", to: workspace.appendingPathComponent("one.txt"))
        let second = try write("two", to: workspace.appendingPathComponent("two.txt"))
        let registry = makeRegistry()
        let addedAt = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(registry.record(sessionID: "s", paths: [first.path, second.path], source: .muse, at: addedAt).count, 2)

        try Data("longer".utf8).write(to: first, options: .atomic)
        let updated = registry.record(sessionID: "s", paths: [first.path, first.path, second.path], source: .muse,
                                      at: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(registry.totalCount(), 2, "a repeated path never duplicates an entry")
        let one = updated.first { $0.name == "one.txt" }
        XCTAssertEqual(one?.size, Int64("longer".utf8.count))
        XCTAssertEqual(one?.addedAt, addedAt, "an update keeps the original addedAt")
    }

    // MARK: - GA-015: path canonicalization stays correct

    func testCanonicalURLResolvesLinksDotDotAndMissingTail() throws {
        let root = base.appendingPathComponent("Canon", isDirectory: true)
        let real = root.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "real")
        XCTAssertEqual(try PathConfinement.canonicalURL(for: link.appendingPathComponent("file.txt")).path,
                       real.appendingPathComponent("file.txt").path)

        // ".." inside a link target is collapsed as the file system would.
        let up = root.appendingPathComponent("up")
        try fm.createSymbolicLink(atPath: up.path, withDestinationPath: "real/../real")
        XCTAssertEqual(try PathConfinement.canonicalURL(for: up.appendingPathComponent("x.txt")).path,
                       real.appendingPathComponent("x.txt").path)

        // A dangling link is expanded too, so a destination that does not exist yet can be checked.
        let dangling = root.appendingPathComponent("dangling")
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "missing/target.txt")
        XCTAssertEqual(try PathConfinement.canonicalURL(for: dangling).path,
                       root.appendingPathComponent("missing/target.txt").path)

        // A self-referencing link ends in the symlink-loop error, not a hang.
        let loop = root.appendingPathComponent("loop")
        try fm.createSymbolicLink(atPath: loop.path, withDestinationPath: "loop")
        XCTAssertThrowsError(try PathConfinement.canonicalURL(for: loop))
    }

    // MARK: - GA-015: indexable roots keep the legacy rootfs tree out

    func testLegacyRootfsWorkspaceIsNotAnIndexableRoot() throws {
        // Deletes in the host-visible legacy rootfs tree would bypass libfakefs metadata, so it
        // must stay out of the index; only per-session workspaces are indexed.
        let legacy = base.appendingPathComponent("Poki/LinuxRootfs/data/var/poki/workspace", isDirectory: true)
        let file = try write("legacy", to: legacy.appendingPathComponent("old.txt"))
        let registry = makeRegistry()
        XCTAssertTrue(registry.record(sessionID: "s", paths: [file.path], source: .muse).isEmpty)
        XCTAssertTrue(registry.discover(sessions: []).isEmpty)
        XCTAssertEqual(registry.totalCount(), 0)
    }

    func testPruneMissingKeepsLiveEntriesAcrossSources() throws {
        let workspace = try makeWorkspace("s")
        let museFile = try write("m", to: workspace.appendingPathComponent("m.txt"))
        let docFile = try write("d", to: documents.appendingPathComponent("d.txt"))
        let registry = makeRegistry()
        registry.record(sessionID: "s", paths: [museFile.path], source: .muse)
        registry.record(sessionID: "s", paths: [docFile.path], source: .poki)
        XCTAssertEqual(registry.pruneMissing(), 0)
        try fm.removeItem(at: museFile)
        XCTAssertEqual(registry.pruneMissing(), 1)
        XCTAssertEqual(registry.allSessions().flatMap(\.entries).map(\.name), ["d.txt"])
    }
}
