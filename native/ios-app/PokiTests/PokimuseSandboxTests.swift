import Foundation
import XCTest
@testable import Poki

// MARK: - Fixture

/// A disposable on-disk layout shared by the sandbox tests:
///
///     <base>/Sandbox        the sandbox root (fs)
///     <base>/Sandbox2       a sibling whose name shares the root's prefix
///     <base>/outside        files that must never be reachable from the sandbox
final class SandboxFixture {
    let fm = FileManager.default
    let base: URL
    let root: URL
    let root2: URL
    let outside: URL
    let fs: SandboxFileSystem
    let shell: SandboxShell

    init() throws {
        base = fm.temporaryDirectory.appendingPathComponent("pokimuse-sandbox-tests-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Sandbox", isDirectory: true)
        root2 = base.appendingPathComponent("Sandbox2", isDirectory: true)
        outside = base.appendingPathComponent("outside", isDirectory: true)
        for directory in [base, root, root2, outside.appendingPathComponent("nested")] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try SandboxFixture.write(text: "OUTSIDE-SECRET\n", to: outside.appendingPathComponent("secret.txt"))
        try SandboxFixture.write(text: "OUTSIDE-MARKDOWN\n", to: outside.appendingPathComponent("outside.md"))
        try SandboxFixture.write(text: "NESTED-OUTSIDE\n", to: outside.appendingPathComponent("nested/inside.txt"))
        try SandboxFixture.write(text: "SIBLING-SECRET\n", to: root2.appendingPathComponent("secret.txt"))
        fs = SandboxFileSystem(rootURL: root)
        shell = SandboxShell(fs: fs)
    }

    @discardableResult
    static func write(text: String, to url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    @discardableResult
    func run(_ command: String) -> SandboxCommandResult {
        shell.execute(command)
    }

    func cleanup() {
        try? fm.removeItem(at: base)
    }
}

// MARK: - Path rules

final class PokimuseSandboxPathTests: XCTestCase {
    func testLexicalNormalizationStaysInsideTheRoot() {
        XCTAssertEqual(SandboxPath.normalize("~"), "/")
        XCTAssertEqual(SandboxPath.normalize("~/docs"), "/docs")
        XCTAssertEqual(SandboxPath.normalize("~user"), "/~user")
        XCTAssertEqual(SandboxPath.normalize("/etc/passwd"), "/etc/passwd")
        XCTAssertEqual(SandboxPath.normalize("a/./b/../c"), "/a/c")
        XCTAssertEqual(SandboxPath.normalize("../x", cwd: "/a/b"), "/a/x")
        XCTAssertEqual(SandboxPath.normalize("", cwd: "/a/b"), "/a/b")
        XCTAssertEqual(SandboxPath.normalize("/a/b/"), "/a/b")
        XCTAssertNil(SandboxPath.normalize("..", cwd: "/"))
        XCTAssertNil(SandboxPath.normalize("../x", cwd: "/"))
        XCTAssertNil(SandboxPath.normalize("../../etc/passwd", cwd: "/a"))
        XCTAssertNil(SandboxPath.normalize("~/..", cwd: "/a"))
        XCTAssertNil(SandboxPath.normalize("a\0b"))
        XCTAssertNil(SandboxPath.normalize("ok", cwd: "/bad\0cwd"))

        XCTAssertEqual(SandboxPath.parent(of: "/a/b"), "/a")
        XCTAssertEqual(SandboxPath.parent(of: "/a"), "/")
        XCTAssertNil(SandboxPath.parent(of: "/"))
        XCTAssertEqual(SandboxPath.lastComponent(of: "/a/b"), "b")
        XCTAssertEqual(SandboxPath.lastComponent(of: "/"), "/")
        XCTAssertEqual(SandboxPath.appending("/", "x"), "/x")
        XCTAssertEqual(SandboxPath.appending("/a", "x"), "/a/x")
    }

    func testNameValidationAndGlobMatching() {
        for name in ["notes", "New Folder", ".hidden", "~", "a-b_c.txt", "图片"] {
            XCTAssertTrue(SandboxPath.isValidName(name), "\(name) should be a valid entry name")
        }
        for name in ["", " ", ".", "..", "../evil", "a/b", "/abs", "bad\0name", " padded", "trailing " ] {
            XCTAssertFalse(SandboxPath.isValidName(name), "\(name) should be rejected")
        }
        XCTAssertTrue(SandboxPath.globMatch(pattern: "*.txt", name: "notes.txt"))
        XCTAssertTrue(SandboxPath.globMatch(pattern: "*.txt", name: ".txt"))
        XCTAssertFalse(SandboxPath.globMatch(pattern: "*.txt", name: "notes.md"))
        XCTAssertTrue(SandboxPath.globMatch(pattern: "a?c", name: "abc"))
        XCTAssertFalse(SandboxPath.globMatch(pattern: "a?c", name: "ac"))
        XCTAssertTrue(SandboxPath.globMatch(pattern: "*", name: "anything"))
        XCTAssertTrue(SandboxPath.globMatch(pattern: "report-*-final.*", name: "report-2026-final.pdf"))
    }

    func testConfinementComparesPathComponentsNotStringPrefix() {
        let root = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/ABC/Library/Application Support/PokiMuse/Sandbox", isDirectory: true)
        let sibling = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/ABC/Library/Application Support/PokiMuse/Sandbox2", isDirectory: true)
        let child = root.appendingPathComponent("docs/a.txt")
        XCTAssertTrue(PathConfinement.isContained(child, in: root))
        XCTAssertTrue(PathConfinement.isContained(root, in: root))
        XCTAssertFalse(PathConfinement.isContained(sibling, in: root), "a sibling sharing the string prefix is not inside the root")
        XCTAssertFalse(PathConfinement.isContained(sibling.appendingPathComponent("docs/a.txt"), in: root))
        XCTAssertFalse(PathConfinement.isContained(root, in: sibling))
        XCTAssertFalse(PathConfinement.isContained(URL(fileURLWithPath: "/private/var"), in: root))
        XCTAssertFalse(PathConfinement.isContained(URL(fileURLWithPath: "/"), in: root))
        XCTAssertTrue(PathConfinement.isContained(URL(fileURLWithPath: "/"), in: URL(fileURLWithPath: "/")))
    }

    func testCanonicalURLFollowsSymlinkChainsAndDanglingLinks() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("pokimuse-canonical-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let realDir = base.appendingPathComponent("real/dir", isDirectory: true)
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        let realFile = try SandboxFixture.write(text: "canonical\n", to: realDir.appendingPathComponent("file.txt"))
        let link1 = base.appendingPathComponent("link1")
        let link2 = base.appendingPathComponent("link2")
        try fm.createSymbolicLink(atPath: link1.path, withDestinationPath: "link2")
        try fm.createSymbolicLink(at: link2, withDestinationURL: realDir)

        let canonicalDir = try PathConfinement.canonicalURL(for: realDir)
        let canonicalFile = try PathConfinement.canonicalURL(for: link1.appendingPathComponent("file.txt"))
        XCTAssertEqual(canonicalFile.path, canonicalDir.appendingPathComponent("file.txt").path)
        XCTAssertEqual(try Data(contentsOf: canonicalFile), try Data(contentsOf: realFile))
        XCTAssertEqual(try PathConfinement.canonicalURL(for: link1.appendingPathComponent("./file.txt")).path, canonicalFile.path)

        // A dangling link that points out of the sandbox canonicalizes to its outside target,
        // so a boundary check refuses it before a write could create that target.
        let sandbox = base.appendingPathComponent("Sandbox", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let dangling = sandbox.appendingPathComponent("dangling")
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "../outside/new.txt")
        let canonicalDangling = try PathConfinement.canonicalURL(for: dangling)
        let canonicalOutside = try PathConfinement.canonicalURL(for: outside).appendingPathComponent("new.txt")
        XCTAssertEqual(canonicalDangling.path, canonicalOutside.path)
        let canonicalSandbox = try PathConfinement.canonicalURL(for: sandbox)
        XCTAssertFalse(PathConfinement.isContained(canonicalDangling, in: canonicalSandbox))
        XCTAssertFalse(fm.fileExists(atPath: canonicalOutside.path), "canonicalizing must not create anything")
    }
}

// MARK: - Sandbox isolation

final class PokimuseSandboxIsolationTests: XCTestCase {
    private var fx: SandboxFixture!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fx = try SandboxFixture()
    }

    override func tearDownWithError() throws {
        fx?.cleanup()
        fx = nil
        try super.tearDownWithError()
    }

    func testRootIsFixedUnderApplicationSupportPokiMuseSandbox() throws {
        let url = SandboxFileSystem.defaultRootURL(fileManager: .default)
        XCTAssertTrue(url.path.hasSuffix("/PokiMuse/Sandbox"), url.path)
        #if canImport(Darwin)
        // On iOS this is <container>/Library/Application Support/PokiMuse/Sandbox.
        XCTAssertTrue(url.path.contains("/Application Support/PokiMuse/Sandbox"), url.path)
        #endif
        XCTAssertEqual(fx.fs.rootURL.standardizedFileURL.path, fx.root.standardizedFileURL.path)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: fx.fs.rootURL.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        // A root injected through a symlink is canonicalized once and used for every decision.
        let link = fx.base.appendingPathComponent("root-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fx.root)
        let linked = SandboxFileSystem(rootURL: link)
        let expected = try PathConfinement.canonicalURL(for: fx.root)
        XCTAssertEqual(linked.resolvedRootURL.path, expected.path)
        try linked.writeText("/hello.txt", text: "hi\n", append: false)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("hello.txt"), encoding: .utf8), "hi\n")
        XCTAssertFalse(linked.isInsideRoot(fx.root2))
    }

    func testDotDotAboveTheRootIsRejectedInEveryCommand() throws {
        try SandboxFixture.write(text: "LOCAL\n", to: fx.root.appendingPathComponent("local.txt"))
        let escapedEcho = fx.base.appendingPathComponent("escaped-echo.txt")
        let commands = [
            "ls ..", "ls /..", "cat ../outside/secret.txt", "cd ..", "cd /..",
            "mkdir ../newdir", "touch ../touch.txt",
            "echo x > ../escaped-echo.txt", "echo x >> ../escaped-echo.txt",
            "rm -rf ../outside", "find ..", "grep -r OUTSIDE-SECRET ..",
            "cp /local.txt ../escaped-echo.txt", "mv /local.txt ../escaped-echo.txt",
        ]
        for command in commands {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command) should fail: \(result.output)")
            XCTAssertTrue(result.output.contains("escapes the sandbox root"), "\(command): \(result.output)")
            XCTAssertFalse(result.output.contains("OUTSIDE-SECRET"), "\(command): \(result.output)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedEcho.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.base.appendingPathComponent("newdir").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.base.appendingPathComponent("touch.txt").path))
        XCTAssertEqual(try String(contentsOf: fx.outside.appendingPathComponent("secret.txt"), encoding: .utf8), "OUTSIDE-SECRET\n")
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("local.txt"), encoding: .utf8), "LOCAL\n")
        XCTAssertEqual(fx.run("pwd").output, "/\n")

        // The same from a nested working directory.
        XCTAssertFalse(fx.run("mkdir /docs").isError)
        XCTAssertFalse(fx.run("cd /docs").isError)
        let nested = fx.run("cat ../../outside/secret.txt")
        XCTAssertTrue(nested.isError, nested.output)
        XCTAssertTrue(nested.output.contains("escapes the sandbox root"), nested.output)
        XCTAssertEqual(fx.run("pwd").output, "/docs\n")
        XCTAssertFalse(fx.run("cd /").isError)
    }

    func testTildeAndHostAbsolutePathsStayInsideTheSandbox() throws {
        let hostFile = fx.outside.appendingPathComponent("secret.txt")
        let before = try String(contentsOf: hostFile, encoding: .utf8)

        // "~" and "~/" mean the sandbox root, never the app's real home directory.
        XCTAssertEqual(fx.run("cd ~").output, "")
        XCTAssertEqual(fx.run("pwd").output, "/\n")
        XCTAssertFalse(fx.run("echo inside > ~/home-note.txt").isError)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("home-note.txt"), encoding: .utf8), "inside\n")
        XCTAssertFalse(fx.run("mkdir ~/tilde-dir").isError)
        XCTAssertTrue(try fx.fs.isDirectory("/tilde-dir"))
        // "~name" is an ordinary relative name inside the sandbox.
        XCTAssertFalse(fx.run("mkdir ~other").isError)
        XCTAssertTrue(fx.fs.exists("/~other"))

        // A leading "/" is the sandbox root, not the host's root.
        XCTAssertFalse(fx.run("echo sandbox > /absolute.txt").isError)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("absolute.txt"), encoding: .utf8), "sandbox\n")

        // A real host-absolute path is interpreted inside the sandbox; with missing virtual parents
        // it fails, and the host file is never touched.
        let hostWrite = fx.run("echo hacked > \(hostFile.path)")
        XCTAssertTrue(hostWrite.isError, hostWrite.output)
        XCTAssertTrue(hostWrite.output.contains("No such file or directory"), hostWrite.output)
        XCTAssertEqual(try String(contentsOf: hostFile, encoding: .utf8), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.root.path + hostFile.path))
        XCTAssertFalse(fx.fs.exists(hostFile.path), "host absolute paths do not exist inside the sandbox")
    }

    func testNulBytesAreRejectedInPathsCommandsAndNames() throws {
        XCTAssertThrowsError(try fx.fs.resolve("/docs/\0/file")) { error in
            XCTAssertEqual(error as? SandboxError, .invalidPath("/docs/\0/file"))
        }
        XCTAssertThrowsError(try fx.fs.resolve("/ok\0"))
        let before = try fx.fs.list("/").map(\.name)

        let touchResult = fx.run("touch bad\0name.txt")
        XCTAssertTrue(touchResult.isError, touchResult.output)
        XCTAssertTrue(touchResult.output.contains("invalid path"), touchResult.output)
        let echoResult = fx.run("echo hi > bad\0name.txt")
        XCTAssertTrue(echoResult.isError, echoResult.output)
        XCTAssertTrue(echoResult.output.contains("invalid path"), echoResult.output)
        XCTAssertEqual(try fx.fs.list("/").map(\.name), before, "no entry may be created from a NUL-containing path")

        // "~" plus NUL is still rejected.
        let tildeNul = fx.run("cat ~/\0secret")
        XCTAssertTrue(tildeNul.isError, tildeNul.output)
        XCTAssertFalse(SandboxPath.isValidName("bad\0name"))
    }

    func testSiblingWithSharedNamePrefixIsOutside() throws {
        let fm = FileManager.default
        let relativeLink = fx.root.appendingPathComponent("sibling")
        let absoluteLink = fx.root.appendingPathComponent("sibling-abs")
        try fm.createSymbolicLink(atPath: relativeLink.path, withDestinationPath: "../Sandbox2")
        try fm.createSymbolicLink(at: absoluteLink, withDestinationURL: fx.root2)
        try SandboxFixture.write(text: "LOCAL\n", to: fx.root.appendingPathComponent("local.txt"))
        let secretURL = fx.root2.appendingPathComponent("secret.txt")
        let before = try String(contentsOf: secretURL, encoding: .utf8)

        // The root and its sibling share a character prefix but not a path-component boundary.
        XCTAssertEqual(fx.root.standardizedFileURL.path + "2", fx.root2.standardizedFileURL.path)
        XCTAssertFalse(fx.fs.isInsideRoot(fx.root2))
        XCTAssertFalse(fx.fs.isInsideRoot(secretURL))
        XCTAssertTrue(fx.fs.isInsideRoot(fx.root))

        for link in ["sibling", "sibling-abs"] {
            let commands = [
                "ls /\(link)", "cd /\(link)", "cat /\(link)/secret.txt",
                "echo hacked > /\(link)/secret.txt", "echo hacked >> /\(link)/secret.txt",
                "touch /\(link)/secret.txt", "mkdir /\(link)/newdir", "rm -rf /\(link)/secret.txt",
                "cp /\(link)/secret.txt /copied.txt", "cp /local.txt /\(link)/copied.txt",
                "mv /\(link)/secret.txt /stolen.txt", "mv /local.txt /\(link)/moved.txt",
                "find /\(link)", "grep OUTSIDE /\(link)/secret.txt", "grep -r OUTSIDE /\(link)",
            ]
            for command in commands {
                let result = fx.run(command)
                XCTAssertTrue(result.isError, "\(command): \(result.output)")
                XCTAssertTrue(result.output.contains("escapes the sandbox root"), "\(command): \(result.output)")
                XCTAssertFalse(result.output.contains("SIBLING-SECRET"), "\(command): \(result.output)")
            }
        }
        XCTAssertEqual(try String(contentsOf: secretURL, encoding: .utf8), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fx.root2.path).sorted(), ["secret.txt"], "nothing may be created or removed in the sibling")
        XCTAssertFalse(fx.fs.exists("/copied.txt"))
        XCTAssertFalse(fx.fs.exists("/stolen.txt"))
        XCTAssertTrue(fx.fs.exists("/local.txt"))
        XCTAssertEqual(fx.run("pwd").output, "/\n")

        // Discovery never lists outside names.
        let findAll = fx.run("find / -name \"secret.txt\"")
        XCTAssertFalse(findAll.isError, findAll.output)
        XCTAssertFalse(findAll.output.contains("secret.txt"), findAll.output)
        let grepAll = fx.run("grep -r OUTSIDE-SECRET /")
        XCTAssertFalse(grepAll.output.contains("OUTSIDE-SECRET"), grepAll.output)

        // Unlinking the link itself is fine and leaves the sibling untouched.
        let removeLink = fx.run("rm -r /sibling")
        XCTAssertFalse(removeLink.isError, removeLink.output)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: relativeLink.path))
        XCTAssertEqual(try String(contentsOf: secretURL, encoding: .utf8), before)
        XCTAssertTrue(fm.fileExists(atPath: absoluteLink.path) || (try? fm.destinationOfSymbolicLink(atPath: absoluteLink.path)) != nil)
    }

    func testSymlinksToOutsideFilesAreNeverFollowedOrWrittenThrough() throws {
        let fm = FileManager.default
        let target = fx.outside.appendingPathComponent("secret.txt")
        let before = try String(contentsOf: target, encoding: .utf8)
        try SandboxFixture.write(text: "LOCAL\n", to: fx.root.appendingPathComponent("local.txt"))
        let relativeLink = fx.root.appendingPathComponent("leak.txt")
        let absoluteLink = fx.root.appendingPathComponent("leak-abs.txt")
        let chainLink = fx.root.appendingPathComponent("chain.txt")
        try fm.createSymbolicLink(atPath: relativeLink.path, withDestinationPath: "../outside/secret.txt")
        try fm.createSymbolicLink(at: absoluteLink, withDestinationURL: target)
        try fm.createSymbolicLink(atPath: chainLink.path, withDestinationPath: "leak.txt")

        XCTAssertFalse(fx.fs.isInsideRoot(relativeLink))
        XCTAssertFalse(fx.fs.isInsideRoot(target))

        for name in ["leak.txt", "leak-abs.txt", "chain.txt"] {
            let commands = [
                "cat /\(name)", "ls /\(name)", "cd /\(name)",
                "echo hacked > /\(name)", "echo hacked >> /\(name)", "touch /\(name)",
                "cp /\(name) /stolen.txt", "cp /local.txt /\(name)", "mv /local.txt /\(name)",
                "grep OUTSIDE /\(name)",
            ]
            for command in commands {
                let result = fx.run(command)
                XCTAssertTrue(result.isError, "\(command): \(result.output)")
                XCTAssertFalse(result.output.contains("OUTSIDE-SECRET"), "\(command): \(result.output)")
            }
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before)
        XCTAssertFalse(fx.fs.exists("/stolen.txt"))
        XCTAssertTrue(fx.fs.exists("/local.txt"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fx.outside.path).sorted(), ["nested", "outside.md", "secret.txt"])

        // Direct engine access is refused the same way.
        for name in ["/leak.txt", "/leak-abs.txt", "/chain.txt"] {
            XCTAssertThrowsError(try fx.fs.readData(name)) { XCTAssertEqual($0 as? SandboxError, .escapesRoot(name)) }
            XCTAssertThrowsError(try fx.fs.readText(name)) { XCTAssertEqual($0 as? SandboxError, .escapesRoot(name)) }
            XCTAssertThrowsError(try fx.fs.writeText(name, text: "hacked\n", append: false)) { XCTAssertEqual($0 as? SandboxError, .escapesRoot(name)) }
            XCTAssertThrowsError(try fx.fs.writeText(name, text: "hacked\n", append: true)) { XCTAssertEqual($0 as? SandboxError, .escapesRoot(name)) }
            XCTAssertThrowsError(try fx.fs.touch(name)) { XCTAssertEqual($0 as? SandboxError, .escapesRoot(name)) }
            XCTAssertThrowsError(try fx.fs.createDirectory(name)) { XCTAssertEqual($0 as? SandboxError, .escapesRoot(name)) }
        }
        // A whole-tree search does not leak through the links.
        let treeGrep = fx.run("grep -rn OUTSIDE-SECRET /")
        XCTAssertFalse(treeGrep.isError, treeGrep.output)
        XCTAssertFalse(treeGrep.output.contains("OUTSIDE-SECRET"), treeGrep.output)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before)

        // Moving or removing a link acts on the link itself, never on the outside file.
        let moved = fx.run("mv /leak.txt /moved-link.txt")
        XCTAssertFalse(moved.isError, moved.output)
        XCTAssertFalse(fm.fileExists(atPath: relativeLink.path))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: fx.root.appendingPathComponent("moved-link.txt").path), "../outside/secret.txt")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before)
        let readMoved = fx.run("cat /moved-link.txt")
        XCTAssertTrue(readMoved.isError, readMoved.output)
        XCTAssertTrue(readMoved.output.contains("escapes the sandbox root"), readMoved.output)
        XCTAssertFalse(fx.run("rm /moved-link.txt").isError)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before)
    }

    func testDanglingSymlinkToOutsideCanNeverBeWrittenThrough() throws {
        let fm = FileManager.default
        let newFile = fx.outside.appendingPathComponent("never-created.txt")
        let dangling = fx.root.appendingPathComponent("dangling")
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "../outside/never-created.txt")
        try SandboxFixture.write(text: "LOCAL\n", to: fx.root.appendingPathComponent("local.txt"))

        for command in ["cat /dangling", "echo hacked > /dangling", "echo hacked >> /dangling", "touch /dangling", "mkdir /dangling", "cp /local.txt /dangling", "mv /local.txt /dangling", "ls /dangling"] {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
            XCTAssertTrue(result.output.contains("escapes the sandbox root"), "\(command): \(result.output)")
        }
        XCTAssertFalse(fm.fileExists(atPath: newFile.path), "a write followed a dangling link out of the root")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fx.outside.path).sorted(), ["nested", "outside.md", "secret.txt"])
        XCTAssertThrowsError(try fx.fs.writeText("/dangling", text: "x\n", append: false))
        XCTAssertFalse(fm.fileExists(atPath: newFile.path))
        XCTAssertTrue(fx.fs.exists("/local.txt"), "the local source of `mv` stays in place")
    }

    func testSymlinksWhoseTargetStaysInsideTheRootStillWork() throws {
        let fm = FileManager.default
        try SandboxFixture.write(text: "real\n", to: fx.root.appendingPathComponent("real.txt"))
        try fm.createDirectory(at: fx.root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: fx.root.appendingPathComponent("alias.txt").path, withDestinationPath: "real.txt")
        try fm.createSymbolicLink(atPath: fx.root.appendingPathComponent("docs-link").path, withDestinationPath: "docs")

        XCTAssertEqual(fx.run("cat /alias.txt").output, "real\n")
        XCTAssertFalse(fx.run("echo updated > /alias.txt").isError)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("real.txt"), encoding: .utf8), "updated\n")

        XCTAssertFalse(fx.run("cd /docs-link").isError)
        XCTAssertEqual(fx.run("pwd").output, "/docs-link\n")
        XCTAssertFalse(fx.run("echo inside > note.txt").isError)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("docs/note.txt"), encoding: .utf8), "inside\n")

        // ls reports the link entry without following it.
        let entries = try fx.fs.list("/")
        let alias = try XCTUnwrap(entries.first { $0.name == "alias.txt" })
        XCTAssertTrue(alias.isSymbolicLink)
        XCTAssertFalse(alias.isDirectory)
        let docsLink = try XCTUnwrap(entries.first { $0.name == "docs-link" })
        XCTAssertTrue(docsLink.isSymbolicLink)
        XCTAssertFalse(docsLink.isDirectory)

        // A link that stays inside the root is fine in a search; the link entry is listed but not descended.
        let found = fx.run("find / -name \"note.txt\"")
        XCTAssertFalse(found.isError, found.output)
        XCTAssertTrue(found.output.contains("/docs/note.txt"), found.output)
        XCTAssertFalse(found.output.contains("/docs-link/note.txt"), found.output)
    }

    func testHardLinksCannotBeWrittenThrough() throws {
        let fm = FileManager.default
        let target = fx.outside.appendingPathComponent("hard-target.txt")
        try SandboxFixture.write(text: "ORIGINAL\n", to: target)
        let link = fx.root.appendingPathComponent("hardlink.txt")
        do {
            try fm.linkItem(at: target, to: link)
        } catch {
            throw XCTSkip("hard links are unavailable here: \(error)")
        }
        XCTAssertEqual((try fm.attributesOfItem(atPath: link.path)[.referenceCount] as? NSNumber)?.intValue, 2)

        // Reading the name that sits inside the root is allowed.
        XCTAssertEqual(fx.run("cat /hardlink.txt").output, "ORIGINAL\n")
        for command in ["echo hacked >> /hardlink.txt", "echo hacked > /hardlink.txt", "touch /hardlink.txt"] {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
            XCTAssertTrue(result.output.contains("hard link"), "\(command): \(result.output)")
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "ORIGINAL\n")
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "ORIGINAL\n")

        // A copy is a new, independent file inside the root and can be written.
        XCTAssertFalse(fx.run("cp /hardlink.txt /copy.txt").isError)
        XCTAssertEqual((try fm.attributesOfItem(atPath: fx.root.appendingPathComponent("copy.txt").path)[.referenceCount] as? NSNumber)?.intValue, 1)
        XCTAssertFalse(fx.run("echo appended >> /copy.txt").isError)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("copy.txt"), encoding: .utf8), "ORIGINAL\nappended\n")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "ORIGINAL\n")
    }

    func testCopyAndMoveDestinationsStayInsideAndNeverRecurseIntoThemselves() throws {
        let fm = FileManager.default
        try SandboxFixture.write(text: "LOCAL\n", to: fx.root.appendingPathComponent("local.txt"))
        try SandboxFixture.write(text: "A\n", to: fx.root.appendingPathComponent("dir/a.txt"))
        let outLink = fx.root.appendingPathComponent("out-link")
        try fm.createSymbolicLink(atPath: outLink.path, withDestinationPath: "../outside")
        let outsideBefore = try fm.contentsOfDirectory(atPath: fx.outside.path).sorted()

        for command in ["cp /local.txt /out-link/copied.txt", "cp -r /dir /out-link/dir-copy", "mv /local.txt /out-link/moved.txt", "mv /dir /out-link/dir-moved", "mkdir /out-link/newdir", "touch /out-link/new.txt"] {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
            XCTAssertTrue(result.output.contains("escapes the sandbox root"), "\(command): \(result.output)")
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fx.outside.path).sorted(), outsideBefore)
        XCTAssertTrue(fx.fs.exists("/local.txt"))
        XCTAssertTrue(try fx.fs.isDirectory("/dir"))

        let missing = fx.run("cp /local.txt /missing/deep/copy.txt")
        XCTAssertTrue(missing.isError, missing.output)
        XCTAssertTrue(missing.output.contains("No such file or directory"), missing.output)
        XCTAssertFalse(fx.fs.exists("/missing"))

        let copyIntoSelf = fx.run("cp -r /dir /dir/inner")
        XCTAssertTrue(copyIntoSelf.isError, copyIntoSelf.output)
        let moveIntoSelf = fx.run("mv /dir /dir/inner")
        XCTAssertTrue(moveIntoSelf.isError, moveIntoSelf.output)
        XCTAssertFalse(fx.fs.exists("/dir/inner"))

        let withoutRecursive = fx.run("cp /dir /dir-copy")
        XCTAssertTrue(withoutRecursive.isError, withoutRecursive.output)
        XCTAssertTrue(withoutRecursive.output.contains("-r"), withoutRecursive.output)
        XCTAssertFalse(fx.run("cp -r /dir /dir-copy").isError)
        XCTAssertEqual(try String(contentsOf: fx.root.appendingPathComponent("dir-copy/a.txt"), encoding: .utf8), "A\n")

        // cp/mv through ".." destinations are rejected before touching either side.
        for command in ["cp /local.txt /../outside/copied.txt", "mv /local.txt /../outside/moved.txt"] {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
            XCTAssertTrue(result.output.contains("escapes the sandbox root"), "\(command): \(result.output)")
        }
        XCTAssertTrue(fx.fs.exists("/local.txt"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fx.outside.path).sorted(), outsideBefore)
    }

    func testFindNeverDescendsThroughSymlinksOrLeavesTheRoot() throws {
        let fm = FileManager.default
        try SandboxFixture.write(text: "docs\n", to: fx.root.appendingPathComponent("docs/a.txt"))
        try SandboxFixture.write(text: "deep\n", to: fx.root.appendingPathComponent("docs/sub/b.txt"))
        try SandboxFixture.write(text: "local md\n", to: fx.root.appendingPathComponent("docs/notes.md"))
        try fm.createSymbolicLink(atPath: fx.root.appendingPathComponent("docs/escape").path, withDestinationPath: "../../outside")
        try fm.createSymbolicLink(atPath: fx.root.appendingPathComponent("loop").path, withDestinationPath: ".")

        let all = fx.run("find /")
        XCTAssertFalse(all.isError, all.output)
        let allPaths = all.output.split(separator: "\n").map(String.init)
        XCTAssertTrue(allPaths.contains("/docs/a.txt"), all.output)
        XCTAssertTrue(allPaths.contains("/docs/sub/b.txt"), all.output)
        XCTAssertTrue(allPaths.contains("/docs/escape"), "the link itself is listed: \(all.output)")
        XCTAssertTrue(allPaths.contains("/loop"), all.output)
        XCTAssertFalse(allPaths.contains { $0.contains("/docs/escape/") }, all.output)
        XCTAssertFalse(allPaths.contains { $0.contains("secret.txt") || $0.contains("/outside") && !$0.hasSuffix("/escape") }, all.output)
        XCTAssertFalse(allPaths.contains("/loop/docs/a.txt"), "the loop link is not descended")

        let txt = fx.run("find / -name \"*.txt\"")
        XCTAssertFalse(txt.isError, txt.output)
        XCTAssertEqual(Set(txt.output.split(separator: "\n").map(String.init)), ["/docs/a.txt", "/docs/sub/b.txt"], txt.output)
        XCTAssertFalse(txt.output.contains("secret.txt"))
        XCTAssertFalse(txt.output.contains("inside.txt"))

        let markdown = fx.run("find / -name \"*.md\"")
        XCTAssertEqual(markdown.output, "/docs/notes.md\n", markdown.output)

        // Starting at a link is resolved and confined; an outside link is refused.
        XCTAssertTrue(fx.run("find /docs/escape").isError)
        let loop = fx.run("find /loop")
        XCTAssertFalse(loop.isError, loop.output)
        XCTAssertTrue(loop.output.contains("/loop/docs/a.txt"), loop.output)
        XCTAssertFalse(loop.output.contains("/loop/loop/loop"), loop.output)
        XCTAssertFalse(loop.output.contains("outside"))

        // Recursive grep uses the same walk and never leaks outside content.
        let grepAll = fx.run("grep -r OUTSIDE-SECRET /")
        XCTAssertFalse(grepAll.isError, grepAll.output)
        XCTAssertFalse(grepAll.output.contains("OUTSIDE-SECRET"), grepAll.output)
        XCTAssertFalse(grepAll.output.contains("secret.txt"), grepAll.output)
    }

    func testRecursiveRemoveStaysInsideTheRoot() throws {
        let fm = FileManager.default
        try SandboxFixture.write(text: "x\n", to: fx.root.appendingPathComponent("dir/file.txt"))
        try SandboxFixture.write(text: "y\n", to: fx.root.appendingPathComponent("dir/sub/deep.txt"))
        try SandboxFixture.write(text: "keep\n", to: fx.root.appendingPathComponent("keep.txt"))
        let escapeLink = fx.root.appendingPathComponent("escape")
        try fm.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "../outside")
        let outsideBefore = try fm.contentsOfDirectory(atPath: fx.outside.path).sorted()

        let refused = fx.run("rm /dir")
        XCTAssertTrue(refused.isError, refused.output)
        XCTAssertTrue(refused.output.contains("is a directory"), refused.output)
        XCTAssertTrue(fx.fs.exists("/dir/file.txt"))

        // Removing the sandbox root itself is always refused, with or without -f.
        for command in ["rm /", "rm -r /", "rm -rf /", "rm -rf /.", "rm -rf /.."] {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
        }
        XCTAssertTrue(fx.fs.exists("/keep.txt"), "the root survived")
        XCTAssertTrue(fx.fs.exists("/dir/sub/deep.txt"))
        // A link that points at the root only ever removes the link, never the root's contents.
        let selfLink = fx.root.appendingPathComponent("self-link")
        try fm.createSymbolicLink(atPath: selfLink.path, withDestinationPath: ".")
        let selfRemoval = fx.run("rm -rf /self-link")
        XCTAssertFalse(selfRemoval.isError, selfRemoval.output)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: selfLink.path))
        XCTAssertTrue(fx.fs.exists("/keep.txt"))
        XCTAssertTrue(fx.fs.exists("/dir/sub/deep.txt"))

        // A link to an outside directory can be unlinked, but never its target or the target's contents.
        let throughLink = fx.run("rm -rf /escape/nested")
        XCTAssertTrue(throughLink.isError, throughLink.output)
        XCTAssertTrue(throughLink.output.contains("escapes the sandbox root"), throughLink.output)
        XCTAssertTrue(fm.fileExists(atPath: fx.outside.appendingPathComponent("nested/inside.txt").path))
        let throughLinkForce = fx.run("rm -rf /escape/secret.txt")
        XCTAssertTrue(throughLinkForce.isError, throughLinkForce.output)
        XCTAssertTrue(fm.fileExists(atPath: fx.outside.appendingPathComponent("secret.txt").path))
        XCTAssertFalse(fx.run("rm -r /escape").isError)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: escapeLink.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: fx.outside.path).sorted(), outsideBefore)

        // rm -f of a missing path is quiet, plain rm reports it; -f never swallows an escape.
        XCTAssertFalse(fx.run("rm -f /missing.txt").isError)
        XCTAssertTrue(fx.run("rm /missing.txt").isError)
        XCTAssertTrue(fx.run("rm -f ../outside/secret.txt").isError)

        XCTAssertFalse(fx.run("rm -r /dir").isError)
        XCTAssertFalse(fx.fs.exists("/dir"))
        XCTAssertTrue(fx.fs.exists("/keep.txt"))
    }

    func testGrepFileArgumentsCannotReadOutside() throws {
        let fm = FileManager.default
        try SandboxFixture.write(text: "hello SECRET-MARK world\nsecond line\nthird SECRET-MARK\n", to: fx.root.appendingPathComponent("local.txt"))
        try SandboxFixture.write(text: "docs see SECRET-MARK\n", to: fx.root.appendingPathComponent("docs/readme.md"))
        try SandboxFixture.write(text: "binary\u{0}SECRET-MARK\n", to: fx.root.appendingPathComponent("docs/blob.bin"))

        let single = fx.run("grep SECRET-MARK /local.txt")
        XCTAssertFalse(single.isError, single.output)
        XCTAssertEqual(single.output, "hello SECRET-MARK world\nthird SECRET-MARK\n")
        let numbered = fx.run("grep -n world /local.txt")
        XCTAssertEqual(numbered.output, "1:hello SECRET-MARK world\n")
        let insensitive = fx.run("grep -i secret-mark /local.txt")
        XCTAssertEqual(insensitive.output, "hello SECRET-MARK world\nthird SECRET-MARK\n")

        let recursive = fx.run("grep -rn SECRET-MARK /")
        XCTAssertFalse(recursive.isError, recursive.output)
        XCTAssertTrue(recursive.output.contains("/local.txt:1:hello SECRET-MARK world"), recursive.output)
        XCTAssertTrue(recursive.output.contains("/docs/readme.md:1:docs see SECRET-MARK"), recursive.output)
        XCTAssertFalse(recursive.output.contains("OUTSIDE-SECRET"), recursive.output)
        XCTAssertFalse(recursive.output.contains("blob.bin"), recursive.output)

        let leakLink = fx.root.appendingPathComponent("leak")
        let leakDir = fx.root.appendingPathComponent("leak-dir")
        try fm.createSymbolicLink(atPath: leakLink.path, withDestinationPath: "../outside/secret.txt")
        try fm.createSymbolicLink(atPath: leakDir.path, withDestinationPath: "../outside")
        for command in ["grep OUTSIDE-SECRET /leak", "grep -r OUTSIDE-SECRET /leak-dir", "grep OUTSIDE-SECRET /leak-dir/secret.txt", "grep OUTSIDE-SECRET /leak"] {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
            XCTAssertTrue(result.output.contains("escapes the sandbox root"), "\(command): \(result.output)")
            XCTAssertFalse(result.output.contains("OUTSIDE-SECRET"), "\(command): \(result.output)")
        }
        let wholeTree = fx.run("grep -r OUTSIDE-SECRET /")
        XCTAssertFalse(wholeTree.isError, wholeTree.output)
        XCTAssertFalse(wholeTree.output.contains("OUTSIDE-SECRET"), wholeTree.output)

        // grep without -r refuses a directory, and without a file refuses to read no input.
        XCTAssertTrue(fx.run("grep SECRET /").isError)
        XCTAssertTrue(fx.run("grep SECRET").isError)
        XCTAssertTrue(fx.run("grep [ SECRET /local.txt").isError)
    }
}

// MARK: - Shell commands and history

final class PokimuseSandboxShellTests: XCTestCase {
    private var fx: SandboxFixture!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fx = try SandboxFixture()
    }

    override func tearDownWithError() throws {
        fx?.cleanup()
        fx = nil
        try super.tearDownWithError()
    }

    func testCoreCommandsCreateReadCopyMoveAndRemove() throws {
        XCTAssertEqual(fx.run("pwd").output, "/\n")
        XCTAssertFalse(fx.run("mkdir -p /docs/sub").isError)
        XCTAssertTrue(try fx.fs.isDirectory("/docs/sub"))
        XCTAssertFalse(fx.run("cd /docs").isError)
        XCTAssertEqual(fx.run("pwd").output, "/docs\n")
        XCTAssertFalse(fx.run("touch note.txt").isError)
        XCTAssertEqual(fx.run("ls").output, "note.txt\nsub/\n")

        XCTAssertEqual(fx.run("echo hello > note.txt").output, "")
        XCTAssertEqual(fx.run("cat note.txt").output, "hello\n")
        XCTAssertFalse(fx.run("echo world >> note.txt").isError)
        XCTAssertEqual(fx.run("cat note.txt").output, "hello\nworld\n")
        XCTAssertFalse(fx.run("echo -n raw > raw.txt").isError)
        XCTAssertEqual(try fx.fs.readText("/docs/raw.txt"), "raw")

        XCTAssertFalse(fx.run("cp note.txt copy.txt").isError)
        XCTAssertEqual(fx.run("cat copy.txt").output, "hello\nworld\n")
        XCTAssertFalse(fx.run("mv copy.txt moved.txt").isError)
        XCTAssertEqual(fx.run("ls").output, "moved.txt\nnote.txt\nraw.txt\nsub/\n")
        XCTAssertFalse(fx.run("rm moved.txt").isError)
        XCTAssertFalse(fx.fs.exists("/docs/moved.txt"))

        XCTAssertEqual(fx.run("cd ..").output, "")
        XCTAssertEqual(fx.run("pwd").output, "/\n")
        XCTAssertEqual(fx.run("cd -").output, "/docs\n")
        XCTAssertEqual(fx.run("pwd").output, "/docs\n")

        XCTAssertTrue(fx.run("mkdir a/b/c").isError)
        XCTAssertFalse(fx.run("mkdir -p a/b/c").isError)
        XCTAssertTrue(try fx.fs.isDirectory("/docs/a/b/c"))

        XCTAssertFalse(fx.run("touch .hidden").isError)
        XCTAssertFalse(fx.run("ls").output.contains(".hidden"))
        XCTAssertTrue(fx.run("ls -a").output.contains(".hidden"))
        let long = fx.run("ls -l note.txt")
        XCTAssertFalse(long.isError, long.output)
        XCTAssertTrue(long.output.hasPrefix("-rw-r--r--"), long.output)

        XCTAssertFalse(fx.run("echo \"hello > world\" > quoted.txt").isError)
        XCTAssertEqual(fx.run("cat quoted.txt").output, "hello > world\n")

        // cd without an argument returns to the sandbox root.
        XCTAssertFalse(fx.run("cd").isError)
        XCTAssertEqual(fx.run("pwd").output, "/\n")
    }

    func testMissingOperandsAndSyntaxErrorsAreReported() throws {
        let cases: [(String, String)] = [
            ("cat", "missing file operand"),
            ("cat /nope.txt", "No such file or directory"),
            ("cd /nope", "No such file or directory"),
            ("mkdir", "missing operand"),
            ("touch", "missing file operand"),
            ("rm", "missing operand"),
            ("cp", "missing file operand"),
            ("mv", "missing file operand"),
            ("grep", "missing pattern"),
            ("grep x", "missing file operand"),
            ("ls /nope", "No such file or directory"),
            ("ls -z", "invalid option"),
            ("frobnicate", "command not found"),
            ("echo \"unterminated", "syntax error"),
            ("echo hi >", "missing redirection target"),
            ("echo a > x > y", "multiple redirections"),
            ("echo hi > /missing/dir/file.txt", "No such file or directory"),
            ("cp /missing.txt /x.txt", "No such file or directory"),
            ("mv /missing.txt /x.txt", "No such file or directory"),
            ("cp /a.txt", "missing file operand"),
            ("find / -name", "missing argument"),
            ("find / -bogus", "unknown predicate"),
            ("mkdir -z /x", "invalid option"),
        ]
        for (command, expected) in cases {
            let result = fx.run(command)
            XCTAssertTrue(result.isError, "\(command): \(result.output)")
            XCTAssertTrue(result.output.contains(expected), "\(command): \(result.output)")
        }
        // A failed command does not create its destination file.
        XCTAssertFalse(fx.fs.exists("/x.txt"))
        // Errors never execute anything through a host shell.
        let injection = fx.run("echo hi; touch /should-not-exist")
        XCTAssertFalse(injection.isError)
        XCTAssertFalse(fx.fs.exists("/should-not-exist"))
    }

    func testInfoCommandsAndRedirectVariants() throws {
        let help = fx.run("help")
        XCTAssertFalse(help.isError)
        for name in ["ls", "pwd", "cd", "cat", "mkdir", "touch", "rm", "cp", "mv", "echo", "find", "grep", "clear", "df", "date", "whoami"] {
            XCTAssertTrue(help.output.contains(name), "help should document \(name)")
        }
        let clear = fx.run("clear")
        XCTAssertTrue(clear.clearsScreen)
        XCTAssertFalse(clear.isError)
        XCTAssertEqual(fx.run("whoami").output, "pokimuse\n")
        let date = fx.run("date").output.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotNil(date.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} [+-]\d{2}:?\d{2}$"#, options: .regularExpression), date)
        let df = fx.run("df")
        XCTAssertFalse(df.isError, df.output)
        XCTAssertTrue(df.output.contains("sandbox"), df.output)
        XCTAssertTrue(df.output.contains("Filesystem"), df.output)

        XCTAssertFalse(fx.run("echo first > file.txt").isError)
        XCTAssertFalse(fx.run("echo second >> file.txt").isError)
        XCTAssertEqual(fx.run("cat file.txt").output, "first\nsecond\n")
        XCTAssertFalse(fx.run("echo replaced > file.txt").isError)
        XCTAssertEqual(fx.run("cat file.txt").output, "replaced\n")
        XCTAssertFalse(fx.run("echo -n tail >> file.txt").isError)
        XCTAssertEqual(try fx.fs.readText("/file.txt"), "replaced\ntail")
        XCTAssertEqual(fx.run("echo one   two \"three four\"").output, "one two three four\n")
        XCTAssertFalse(fx.run("cp file.txt \"space name.txt\"").isError)
        XCTAssertTrue(fx.fs.exists("/space name.txt"))

        // A redirection target may be quoted too.
        XCTAssertFalse(fx.run("echo quoted > \"out name.txt\"").isError)
        XCTAssertEqual(fx.run("cat \"out name.txt\"").output, "quoted\n")
    }

    func testHistoryRecordsCommandsAndNavigates() throws {
        fx.run("pwd")
        fx.run("pwd")
        fx.run("whoami")
        XCTAssertEqual(fx.shell.history, ["pwd", "whoami"], "a repeated consecutive command is not stored twice")
        XCTAssertEqual(fx.run("history").output, "   1  pwd\n   2  whoami\n   3  history\n")
        XCTAssertEqual(fx.shell.historyPrevious("draft"), "history")
        XCTAssertEqual(fx.shell.historyPrevious("draft"), "whoami")
        XCTAssertEqual(fx.shell.historyPrevious("draft"), "pwd")
        XCTAssertEqual(fx.shell.historyPrevious("draft"), "pwd")
        XCTAssertEqual(fx.shell.historyNext(), "whoami")
        XCTAssertEqual(fx.shell.historyNext(), "history")
        XCTAssertEqual(fx.shell.historyNext(), "draft")
        XCTAssertNil(fx.shell.historyNext())

        XCTAssertTrue(fx.run("   ").output.isEmpty)
        XCTAssertEqual(fx.shell.history, ["pwd", "whoami", "history"])

        let limited = SandboxShell(fs: fx.fs, historyLimit: 2)
        limited.execute("pwd")
        limited.execute("whoami")
        limited.execute("date")
        XCTAssertEqual(limited.history, ["whoami", "date"])
        XCTAssertEqual(SandboxShell(fs: fx.fs, history: ["pwd", "whoami"], historyLimit: 2).history, ["pwd", "whoami"])
    }
}

// MARK: - App file browser store

final class PokimuseSandboxAppFileTests: XCTestCase {
    private var base: URL!
    private var home: URL!
    private var home2: URL!
    private var outside: URL!
    private var store: AppFileStore!
    private var fm: FileManager { FileManager.default }

    override func setUpWithError() throws {
        try super.setUpWithError()
        base = fm.temporaryDirectory.appendingPathComponent("pokimuse-app-files-\(UUID().uuidString)", isDirectory: true)
        home = base.appendingPathComponent("home", isDirectory: true)
        home2 = base.appendingPathComponent("home2", isDirectory: true)
        outside = base.appendingPathComponent("outside", isDirectory: true)
        let homeDir: URL = home
        let home2Dir: URL = home2
        let outsideDir: URL = outside
        for directory in [
            homeDir.appendingPathComponent("Documents"),
            homeDir.appendingPathComponent("Library/Application Support/PokiMuse/Sandbox"),
            homeDir.appendingPathComponent("Library/Caches"),
            homeDir.appendingPathComponent("tmp"),
            home2Dir.appendingPathComponent("Documents"),
            outsideDir,
        ] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        store = AppFileStore(homeURL: home)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: base)
        store = nil
        try super.tearDownWithError()
    }

    private func assertEscapes(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try store.resolve(url), file: file, line: line) { error in
            guard let sandbox = error as? SandboxError, case .escapesRoot = sandbox else {
                return XCTFail("expected escapesRoot, got \(error)", file: file, line: line)
            }
        }
    }

    func testRootsAreOnlyDocumentsAndDedicatedUserFolder() throws {
        XCTAssertEqual(store.roots.map(\.id), ["documents", "user-files"])
        XCTAssertEqual(store.roots.map(\.title), ["Documents", "PokiMuse Files"])
        XCTAssertEqual(store.roots[0].url.standardizedFileURL.path, home.appendingPathComponent("Documents").standardizedFileURL.path)
        let filesPath = home.appendingPathComponent("Library/Application Support/PokiMuse/Files").standardizedFileURL.path
        XCTAssertEqual(store.roots[1].url.standardizedFileURL.path, filesPath)
        XCTAssertEqual(store.userFilesRootURL.standardizedFileURL.path, filesPath)
        XCTAssertEqual(store.sandboxRootURL.standardizedFileURL.path, home.appendingPathComponent("Library/Application Support/PokiMuse/Sandbox").standardizedFileURL.path)

        // The dedicated folder is created on first run and is empty; Sandbox is managed by the Sandbox tab only.
        XCTAssertTrue(store.canView(store.userFilesRootURL))
        XCTAssertTrue(try store.items(in: store.userFilesRootURL).isEmpty)
        XCTAssertFalse(store.roots.contains { $0.url.standardizedFileURL.path == store.sandboxRootURL.standardizedFileURL.path })
        XCTAssertFalse(store.canView(store.sandboxRootURL))
        XCTAssertThrowsError(try store.items(in: store.sandboxRootURL))

        // Application Support, Caches and tmp are no longer browsable roots.
        for url in [
            home.appendingPathComponent("Library/Application Support"),
            home.appendingPathComponent("Library/Caches"),
            home.appendingPathComponent("tmp"),
        ] {
            XCTAssertFalse(store.canView(url), url.path)
            XCTAssertThrowsError(try store.items(in: url))
        }

        // A fresh home gets both visible roots created by the store itself, and nothing else.
        let freshHome = base.appendingPathComponent("fresh-home", isDirectory: true)
        let fresh = AppFileStore(homeURL: freshHome)
        XCTAssertEqual(fresh.roots.count, 2)
        var isDir: ObjCBool = false
        XCTAssertTrue(fm.fileExists(atPath: freshHome.appendingPathComponent("Documents").path, isDirectory: &isDir) && isDir.boolValue)
        XCTAssertTrue(fm.fileExists(atPath: freshHome.appendingPathComponent("Library/Application Support/PokiMuse/Files").path, isDirectory: &isDir) && isDir.boolValue)
        XCTAssertFalse(fm.fileExists(atPath: freshHome.appendingPathComponent("Library/Caches").path))
        XCTAssertFalse(fm.fileExists(atPath: freshHome.appendingPathComponent("tmp").path))
    }

    func testListingHidesSensitiveEntriesFoldersAndPackages() throws {
        let docs = store.documentsRootURL
        let visibleFiles = ["notes.txt", "photo.png"]
        let hiddenTopLevel = [
            "pairing-1234.plist", "pairing.plist", "api-key.txt", "myToken.json", "password.txt",
            "secret-plan.md", "identity.card", "credentials.csv", "auth-state.json", "vault.db",
            "config.json", "settings.json", "monkey-notes.md", "App.ipa", "package.ipsw",
            "profile.mobileprovision", "cert.p12", "deploy.mobileconfig", "debug.cer", "archive.xcarchive",
        ]
        let hiddenDirectories = ["Backups", "Logs", "logs", "ContextArchives", "Updates", "AgentBackup", "SettingsVault", "Keychain", "Caches"]
        for name in visibleFiles {
            try SandboxFixture.write(text: "visible\n", to: docs.appendingPathComponent(name))
        }
        for name in hiddenTopLevel {
            try SandboxFixture.write(text: "SENSITIVE\n", to: docs.appendingPathComponent(name))
        }
        for name in hiddenDirectories {
            try SandboxFixture.write(text: "SENSITIVE\n", to: docs.appendingPathComponent(name).appendingPathComponent("inside.txt"))
        }
        try SandboxFixture.write(text: "plan\n", to: docs.appendingPathComponent("Project/plan.md"))
        try SandboxFixture.write(text: "old\n", to: docs.appendingPathComponent("Project/Backups/old.txt"))
        // A link to a visible file is listed under its safe name; links to a sensitive file or outside are hidden.
        try fm.createSymbolicLink(atPath: docs.appendingPathComponent("shortcut.txt").path, withDestinationPath: "notes.txt")
        try fm.createSymbolicLink(atPath: docs.appendingPathComponent("sneaky.txt").path, withDestinationPath: "secret-plan.md")
        try fm.createSymbolicLink(atPath: docs.appendingPathComponent("escape").path, withDestinationPath: "../../outside")

        let items = try store.items(in: docs)
        XCTAssertEqual(items.map(\.name), ["Project", "notes.txt", "photo.png", "shortcut.txt"], "only visible entries are listed")
        XCTAssertTrue(items[0].isDirectory)

        // Every hidden item is neither viewable, previewable/shareable nor modifiable, and is left in place.
        for name in hiddenTopLevel + hiddenDirectories + ["sneaky.txt", "escape"] {
            let url = docs.appendingPathComponent(name)
            XCTAssertFalse(store.canView(url), "\(name) must be hidden")
            XCTAssertFalse(store.canModify(url), "\(name) must not be modifiable")
            XCTAssertFalse(store.isDirectory(url), "\(name) must not be enterable")
            XCTAssertThrowsError(try store.preview(url), "\(name) must not be previewable")
            XCTAssertThrowsError(try store.delete(url), "\(name) must not be deletable")
            XCTAssertThrowsError(try store.rename(url, to: "renamed.txt"), "\(name) must not be renamable")
            XCTAssertThrowsError(try store.createFolder(named: "x", in: url))
            XCTAssertTrue(fm.fileExists(atPath: url.path) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil, "\(name) must still exist")
        }
        // Files inside hidden directories cannot be reached through the hidden parent.
        for name in hiddenDirectories {
            let nested = docs.appendingPathComponent(name).appendingPathComponent("inside.txt")
            XCTAssertFalse(store.canView(nested), name)
            XCTAssertThrowsError(try store.preview(nested), name)
            XCTAssertThrowsError(try store.delete(nested), name)
            XCTAssertThrowsError(try store.createFolder(named: "x", in: docs.appendingPathComponent(name)), name)
        }
        XCTAssertEqual(try String(contentsOf: docs.appendingPathComponent("secret-plan.md"), encoding: .utf8), "SENSITIVE\n")
        XCTAssertEqual(try String(contentsOf: docs.appendingPathComponent("Backups/inside.txt"), encoding: .utf8), "SENSITIVE\n")
        XCTAssertEqual(try String(contentsOf: docs.appendingPathComponent("Project/Backups/old.txt"), encoding: .utf8), "old\n")

        // Visible entries work; a folder that holds a hidden item cannot be renamed or deleted as a whole.
        XCTAssertTrue(store.canView(docs.appendingPathComponent("notes.txt")))
        XCTAssertTrue(store.canView(docs.appendingPathComponent("Project")))
        XCTAssertTrue(store.canView(docs.appendingPathComponent("Project/plan.md")))
        XCTAssertFalse(store.canModify(docs.appendingPathComponent("Project")), "a folder containing a hidden item cannot be changed")
        XCTAssertThrowsError(try store.delete(docs.appendingPathComponent("Project")))
        XCTAssertThrowsError(try store.rename(docs.appendingPathComponent("Project"), to: "Renamed"))
        // Visible files inside that folder can still be renamed and deleted individually.
        let plan = docs.appendingPathComponent("Project/plan.md")
        let movedPlan = try store.rename(plan, to: "plan2.md")
        XCTAssertEqual(movedPlan.lastPathComponent, "plan2.md")
        try store.delete(movedPlan)
        XCTAssertFalse(fm.fileExists(atPath: movedPlan.path))
        XCTAssertTrue(store.canModify(docs.appendingPathComponent("notes.txt")))
        XCTAssertTrue(store.canModify(docs.appendingPathComponent("shortcut.txt")))
        XCTAssertEqual(try store.preview(docs.appendingPathComponent("notes.txt")), .text("visible\n", truncated: false))
    }

    func testUserFilesRootAndCreateRenameDeleteRules() throws {
        let docs = store.documentsRootURL
        let files = store.userFilesRootURL

        // Creating inside either root works, including inside the dedicated PokiMuse Files folder.
        let newFolder = try store.createFolder(named: "New Folder", in: docs)
        XCTAssertTrue(store.isDirectory(newFolder))
        let userFolder = try store.createFolder(named: "Drafts", in: files)
        XCTAssertTrue(store.isDirectory(userFolder))
        try SandboxFixture.write(text: "draft\n", to: userFolder.appendingPathComponent("draft.md"))
        try SandboxFixture.write(text: "SENSITIVE\n", to: userFolder.appendingPathComponent("token.txt"))
        try SandboxFixture.write(text: "SENSITIVE\n", to: files.appendingPathComponent("backup-notes.md"))
        XCTAssertEqual(try store.items(in: files).map(\.name), ["Drafts"])
        XCTAssertFalse(store.canView(files.appendingPathComponent("backup-notes.md")))
        XCTAssertEqual(try store.items(in: userFolder).map(\.name), ["draft.md"])
        XCTAssertFalse(store.canView(userFolder.appendingPathComponent("token.txt")))
        XCTAssertEqual(try store.preview(userFolder.appendingPathComponent("draft.md")), .text("draft\n", truncated: false))
        XCTAssertFalse(store.canModify(userFolder), "Drafts contains a hidden token.txt, so the folder itself cannot be changed")

        // Reserved / hidden-style names cannot be created; ordinary names can.
        let reserved = ["", " ", "../evil", "a/b", ".", "..", "bad\0name", "~/evil", " padded ", "trailing ", "secret", "api-key", "pairing-x", "backups", "Logs", "updates", "keychain", "config", "notes.ipa"]
        for bad in reserved {
            XCTAssertThrowsError(try store.createFolder(named: bad, in: docs), "name '\(bad)' should be rejected") { error in
                XCTAssertEqual(error as? SandboxError, .invalidName(bad))
            }
        }
        XCTAssertFalse(fm.fileExists(atPath: docs.appendingPathComponent("secret").path))
        XCTAssertThrowsError(try store.createFolder(named: "New Folder", in: docs)) { XCTAssertEqual($0 as? SandboxError, .alreadyExists("New Folder")) }

        // "~" is just a literal folder name inside the chosen directory, never the home folder.
        let tilde = try store.createFolder(named: "~", in: docs)
        XCTAssertEqual(tilde.path, docs.standardizedFileURL.appendingPathComponent("~").path)
        let renamed = try store.rename(tilde, to: "renamed")
        XCTAssertEqual(renamed.lastPathComponent, "renamed")
        XCTAssertFalse(fm.fileExists(atPath: tilde.path))
        XCTAssertThrowsError(try store.rename(renamed, to: "../outside")) { XCTAssertEqual($0 as? SandboxError, .invalidName("../outside")) }
        XCTAssertThrowsError(try store.rename(renamed, to: "secret")) { XCTAssertEqual($0 as? SandboxError, .invalidName("secret")) }
        XCTAssertThrowsError(try store.rename(renamed, to: "New Folder")) { XCTAssertEqual($0 as? SandboxError, .alreadyExists("New Folder")) }
        try store.delete(renamed)
        XCTAssertFalse(fm.fileExists(atPath: renamed.path))
        XCTAssertThrowsError(try store.delete(renamed)) { XCTAssertEqual($0 as? SandboxError, .notFound("renamed")) }
        try store.delete(newFolder)
        XCTAssertFalse(fm.fileExists(atPath: newFolder.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
    }

    func testContainmentRejectsEscapesAndSimilarPrefixHomes() throws {
        let docs = store.documentsRootURL
        try SandboxFixture.write(text: "inside\n", to: docs.appendingPathComponent("inside.txt"))
        try SandboxFixture.write(text: "SIBLING-HOME\n", to: home2.appendingPathComponent("Documents/sibling.txt"))
        try SandboxFixture.write(text: "OUTSIDE\n", to: outside.appendingPathComponent("secret.txt"))
        let escapingFile = docs.appendingPathComponent("leak.txt")
        let escapingDir = docs.appendingPathComponent("outside-link")
        let siblingHomeLink = docs.appendingPathComponent("home2-link")
        try fm.createSymbolicLink(atPath: escapingFile.path, withDestinationPath: "../../outside/secret.txt")
        try fm.createSymbolicLink(at: escapingDir, withDestinationURL: outside)
        try fm.createSymbolicLink(at: siblingHomeLink, withDestinationURL: home2)

        XCTAssertTrue(store.isContained(home))
        XCTAssertTrue(store.isContained(docs))
        XCTAssertTrue(store.isContained(docs.appendingPathComponent("inside.txt")))
        XCTAssertFalse(store.isContained(home2), "home2 shares home's string prefix but is outside it")
        XCTAssertFalse(store.isContained(home2.appendingPathComponent("Documents/sibling.txt")))

        // Dot-dot paths, host-absolute paths and sibling homes are refused.
        assertEscapes(URL(fileURLWithPath: docs.path + "/../../home2/Documents/sibling.txt"))
        assertEscapes(URL(fileURLWithPath: docs.path + "/../../outside/secret.txt"))
        assertEscapes(URL(fileURLWithPath: "/etc"))
        assertEscapes(URL(fileURLWithPath: "/tmp"))
        assertEscapes(home2.appendingPathComponent("Documents"))
        assertEscapes(escapingFile)
        assertEscapes(escapingDir)
        assertEscapes(escapingDir.appendingPathComponent("secret.txt"))
        assertEscapes(siblingHomeLink)
        assertEscapes(siblingHomeLink.appendingPathComponent("Documents/sibling.txt"))

        // Escaping links are hidden and cannot be entered or modified.
        XCTAssertEqual(try store.items(in: docs).map(\.name), ["inside.txt"])
        XCTAssertThrowsError(try store.items(in: escapingDir))
        XCTAssertThrowsError(try store.items(in: siblingHomeLink))
        XCTAssertThrowsError(try store.delete(escapingFile))
        XCTAssertThrowsError(try store.rename(escapingFile, to: "renamed.txt"))
        XCTAssertThrowsError(try store.createFolder(named: "cleanup", in: escapingDir))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path).sorted(), ["secret.txt"])
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("secret.txt"), encoding: .utf8), "OUTSIDE\n")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: home2.appendingPathComponent("Documents").path), ["sibling.txt"])
        XCTAssertTrue(fm.fileExists(atPath: escapingFile.path), "a refused delete must leave the link in place")
        XCTAssertTrue(try fm.destinationOfSymbolicLink(atPath: escapingFile.path) == "../../outside/secret.txt")

        // Links whose target stays inside the visible root are usable and listed.
        let realDir = docs.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        try SandboxFixture.write(text: "x\n", to: realDir.appendingPathComponent("x.txt"))
        let internalLink = docs.appendingPathComponent("alias")
        try fm.createSymbolicLink(atPath: internalLink.path, withDestinationPath: "real")
        let items = try store.items(in: docs)
        let alias = try XCTUnwrap(items.first { $0.name == "alias" })
        XCTAssertTrue(alias.isDirectory)
        XCTAssertTrue(alias.isSymbolicLink)
        XCTAssertEqual(try store.items(in: internalLink).map(\.name), ["x.txt"])
        XCTAssertEqual(try store.preview(internalLink.appendingPathComponent("x.txt")), .text("x\n", truncated: false))
    }

    func testInternalAppLocationsAreNeverViewableOrModifiable() throws {
        let support = home.appendingPathComponent("Library/Application Support")
        let caches = home.appendingPathComponent("Library/Caches")
        let urls: [(String, URL)] = [
            ("pairing record at container root", home.appendingPathComponent("pairing-abc.plist")),
            ("Poki Backups", support.appendingPathComponent("Poki/Backups/db.sqlite")),
            ("Poki data", support.appendingPathComponent("Poki/data.json")),
            ("PokiMuse ContextArchives", support.appendingPathComponent("PokiMuse/ContextArchives/archive.bin")),
            ("PokiMuse SettingsVault", support.appendingPathComponent("PokiMuse/SettingsVault/vault.bin")),
            ("sandbox", store.sandboxRootURL.appendingPathComponent("file.txt")),
            ("Caches log", caches.appendingPathComponent("app.log")),
            ("Caches any file", caches.appendingPathComponent("cache.db")),
            ("tmp file", home.appendingPathComponent("tmp/session.tmp")),
            ("Preferences", home.appendingPathComponent("Library/Preferences/settings.plist")),
            ("Keychains", home.appendingPathComponent("Library/Keychains/kc.db")),
        ]
        for (label, url) in urls {
            try SandboxFixture.write(text: "SENSITIVE\n", to: url)
            XCTAssertFalse(store.canView(url), "\(label) must not be viewable")
            XCTAssertFalse(store.canModify(url), "\(label) must not be modifiable")
            XCTAssertThrowsError(try store.preview(url), "\(label) must not be previewable")
            XCTAssertThrowsError(try store.delete(url), "\(label) must not be deletable")
            XCTAssertThrowsError(try store.rename(url, to: "x.txt"), "\(label) must not be renamable")
            XCTAssertThrowsError(try store.createFolder(named: "x", in: url), "\(label) must not accept new folders")
            XCTAssertThrowsError(try store.items(in: url), "\(label) must not be listable")
            XCTAssertTrue(fm.fileExists(atPath: url.path), "\(label) must survive")
        }
        // A harmless-looking name at the container root is still outside the two visible roots.
        let rootFile = home.appendingPathComponent("notes.txt")
        try SandboxFixture.write(text: "x\n", to: rootFile)
        XCTAssertFalse(store.canView(rootFile))
        XCTAssertThrowsError(try store.delete(rootFile))
        XCTAssertTrue(fm.fileExists(atPath: rootFile.path))
        // The dedicated user folder stays usable.
        XCTAssertTrue(store.canView(store.userFilesRootURL))
        XCTAssertTrue(store.canCreate(in: store.userFilesRootURL))
    }

    func testTextImageAndTruncatedPreviews() throws {
        let docs = store.documentsRootURL
        let text = docs.appendingPathComponent("hello.txt")
        try SandboxFixture.write(text: "hello preview\n", to: text)
        XCTAssertEqual(try store.preview(text), FilePreviewContent.text("hello preview\n", truncated: false))

        let png = docs.appendingPathComponent("pixel.png")
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])
        try pngBytes.write(to: png)
        guard case .image(let data) = try store.preview(png) else { return XCTFail("expected an image preview") }
        XCTAssertEqual(data, pngBytes)

        let binary = docs.appendingPathComponent("blob.bin")
        try Data([0x00, 0x01, 0x02]).write(to: binary)
        guard case .unsupported = try store.preview(binary) else { return XCTFail("expected an unsupported preview") }

        let big = docs.appendingPathComponent("big.txt")
        try SandboxFixture.write(text: String(repeating: "a", count: 1000), to: big)
        guard case .text(let shown, let truncated) = try FilePreviewReader.read(url: big, maxTextBytes: 100) else {
            return XCTFail("expected a truncated text preview")
        }
        XCTAssertTrue(truncated)
        XCTAssertEqual(shown.count, 100)
    }

    func testSandboxRootAndAppRootsAreProtected() throws {
        let docs = store.documentsRootURL
        let files = store.userFilesRootURL
        let support = home.appendingPathComponent("Library/Application Support")
        let pokiMuse = support.appendingPathComponent("PokiMuse")
        try SandboxFixture.write(text: "sandbox file\n", to: store.sandboxRootURL.appendingPathComponent("keep.txt"))
        try SandboxFixture.write(text: "doc\n", to: docs.appendingPathComponent("note.txt"))

        let homeFolder: URL = home
        for protectedURL in [store.sandboxRootURL, pokiMuse, support, docs, files, homeFolder] {
            XCTAssertThrowsError(try store.delete(protectedURL), "deleting \(protectedURL.path) must be refused")
            XCTAssertThrowsError(try store.rename(protectedURL, to: "Other"), "renaming \(protectedURL.path) must be refused")
        }
        XCTAssertTrue(fm.fileExists(atPath: store.sandboxRootURL.appendingPathComponent("keep.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent("note.txt").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: home.path).sorted(), ["Documents", "Library", "tmp"])

        // Ordinary files and folders below the roots are editable and removable.
        let hello = docs.appendingPathComponent("hello.txt")
        try SandboxFixture.write(text: "hello\n", to: hello)
        let folder = try store.createFolder(named: "scratch", in: docs)
        let renamedFolder = try store.rename(folder, to: "scratch2")
        try store.delete(renamedFolder)
        try store.delete(hello)
        XCTAssertFalse(fm.fileExists(atPath: hello.path))
        XCTAssertFalse(fm.fileExists(atPath: renamedFolder.path))

        // Anything outside the two visible roots is refused, even with a harmless name.
        let sibling = support.appendingPathComponent("PokiMuse2")
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        XCTAssertFalse(store.canView(sibling))
        XCTAssertThrowsError(try store.delete(sibling))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
        // Sandbox content belongs to the Sandbox tab.
        let sandboxFile = store.sandboxRootURL.appendingPathComponent("keep.txt")
        XCTAssertFalse(store.canView(sandboxFile))
        XCTAssertThrowsError(try store.preview(sandboxFile))
        XCTAssertTrue(fm.fileExists(atPath: sandboxFile.path))
    }
}
