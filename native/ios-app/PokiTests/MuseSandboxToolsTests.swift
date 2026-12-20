import Foundation
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class MuseSandboxToolsTests: XCTestCase {
    private static let museNames: Set<String> = ["shell_execute", "file_read", "file_write", "file_edit",
                                                   "skill_install", "skill_list", "skill_remove",
                                                   "plugin_install", "plugin_list", "plugin_enable"]

    private func toolNames(includeMuseSandbox: Bool) -> [String] {
        Harness.toolSpecs(inSplitView: false,
                          includeScreenHistory: false,
                          includeMemoryAttribution: false,
                          includeCountedScroll: false,
                          includeCountedScrollReply: false,
                          includePersonalContext: false,
                          includeAskUser: false,
                          resultCardMode: .all,
                          includeMuseSandbox: includeMuseSandbox).map(\.name)
    }

    // MARK: - Tool catalog

    func testToolSpecsLeaveDefaultChatCatalogUnchanged() {
        let defaultNames = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false).map(\.name)
        let explicitOff = toolNames(includeMuseSandbox: false)
        let enabled = toolNames(includeMuseSandbox: true)

        XCTAssertEqual(defaultNames, explicitOff)
        XCTAssertTrue(defaultNames.allSatisfy { !Self.museNames.contains($0) }, "Default chat tools must not include Muse sandbox tools")
        XCTAssertTrue(Self.museNames.isSubset(of: Set(enabled)), "Muse mode must declare all of its sandbox tools")
        XCTAssertEqual(Array(enabled.prefix(defaultNames.count)), defaultNames, "Enabling Muse sandbox appends tools without reordering existing ones")
        XCTAssertEqual(enabled.count, defaultNames.count + MuseSandboxTools.specs.count)
    }

    func testMuseToolSchemasMatchNanoMuseContract() throws {
        let specs = Dictionary(uniqueKeysWithValues: MuseSandboxTools.specs.map { ($0.name, $0) })
        XCTAssertEqual(Set(specs.keys), Self.museNames)
        XCTAssertEqual(Set(MuseSandboxTools.specs.map(\.name)), Self.museNames)

        func required(_ name: String) -> Set<String> {
            Set((specs[name]?.schema["required"] as? [String]) ?? [])
        }
        func properties(_ name: String) -> Set<String> {
            Set(((specs[name]?.schema["properties"] as? [String: Any]) ?? [:]).keys)
        }

        XCTAssertEqual(required("shell_execute"), ["tool_title", "command"])
        XCTAssertEqual(properties("shell_execute"), ["tool_title", "command", "timeout"])
        XCTAssertEqual(required("file_read"), ["tool_title", "path"])
        XCTAssertEqual(properties("file_read"), ["tool_title", "path", "offset", "lines", "max_length", "direction"])
        XCTAssertEqual(required("file_write"), ["tool_title", "path", "content"])
        XCTAssertEqual(properties("file_write"), ["tool_title", "path", "content", "append", "create_dirs"])
        XCTAssertEqual(required("file_edit"), ["tool_title", "path", "old_string", "new_string"])
        XCTAssertEqual(properties("file_edit"), ["tool_title", "path", "old_string", "new_string", "replace_all"])
        XCTAssertEqual(required("skill_install"), ["tool_title"])
        XCTAssertEqual(properties("skill_install"), ["tool_title", "path", "name", "description", "instructions"])
        XCTAssertEqual(required("skill_list"), ["tool_title"])
        XCTAssertEqual(properties("skill_list"), ["tool_title", "name"])
        XCTAssertEqual(required("skill_remove"), ["tool_title", "name"])
        XCTAssertEqual(properties("skill_remove"), ["tool_title", "name"])
        XCTAssertEqual(required("plugin_install"), ["tool_title", "path"])
        XCTAssertEqual(properties("plugin_install"), ["tool_title", "path", "enable"])
        XCTAssertEqual(required("plugin_list"), ["tool_title"])
        XCTAssertEqual(properties("plugin_list"), ["tool_title"])
        XCTAssertEqual(required("plugin_enable"), ["tool_title", "id"])
        XCTAssertEqual(properties("plugin_enable"), ["tool_title", "id", "enabled"])

        let direction = try XCTUnwrap((specs["file_read"]?.schema["properties"] as? [String: Any])?["direction"] as? [String: Any])
        XCTAssertEqual(direction["enum"] as? [String], ["head", "tail"])
        XCTAssertTrue(MuseSandboxTools.instructions.contains("/var/poki/workspace"))
        XCTAssertTrue(MuseSandboxTools.instructions.contains("shell_execute"))
        XCTAssertTrue(MuseSandboxTools.instructions.contains("tool_title"))
    }

    func testMuseToolSchemasRequireStringToolTitle() throws {
        for spec in MuseSandboxTools.specs {
            let required = try XCTUnwrap(spec.schema["required"] as? [String], "\(spec.name) must declare required fields")
            XCTAssertTrue(required.contains("tool_title"), "\(spec.name) must require tool_title")
            let properties = try XCTUnwrap(spec.schema["properties"] as? [String: Any], "\(spec.name) must declare properties")
            let toolTitle = try XCTUnwrap(properties["tool_title"] as? [String: Any], "\(spec.name) must declare a tool_title property")
            XCTAssertEqual(toolTitle["type"] as? String, "string", "\(spec.name) tool_title must be a string")
            let description = try XCTUnwrap(toolTitle["description"] as? String)
            XCTAssertTrue(description.contains("5-10 word"), "\(spec.name) tool_title description should follow the nanoMuse 5-10 word summary format")
            XCTAssertTrue(description.contains("shown to the user"), "\(spec.name) tool_title description should say it is shown to the user")
        }
    }

    func testTaskInstructionsAddMuseSandboxOnlyWhenEnabled() {
        let task = "List files in the workspace"
        let off = Harness.taskInstructions(for: task, museSandbox: false).text
        let on = Harness.taskInstructions(for: task, museSandbox: true).text
        XCTAssertFalse(off.contains(MuseSandboxTools.instructions))
        XCTAssertFalse(off.contains("Muse mode has the built-in iSH/Alpine Linux sandbox enabled"))
        XCTAssertTrue(on.contains(MuseSandboxTools.instructions))
    }

    func testMuseOnlyToolSpecsDeclareOnlyTheFourSandboxTools() {
        let names = Harness.toolSpecs(inSplitView: false,
                                     includeScreenHistory: false,
                                     includeMemoryAttribution: true,
                                     includeAskUser: true,
                                     resultCardMode: .all,
                                     museOnly: true).map(\.name)
        XCTAssertEqual(Set(names), Self.museNames, "Muse mode declares only its own sandbox tools")
        XCTAssertEqual(names.count, MuseSandboxTools.specs.count)
        for name in ["do", "look", "open_app", "finish_task", "report_plan", "status", "find_app",
                     "screenshot", "hide_live_activity", "ask_user", "web_open", "personal_context",
                     "shell", "skills", "tasks", "memory"] {
            XCTAssertFalse(names.contains(name), "Muse tool catalog must not include \(name)")
        }
        let splitNames = Harness.toolSpecs(inSplitView: true, includeScreenHistory: false, museOnly: true).map(\.name)
        XCTAssertEqual(Set(splitNames), Self.museNames, "museOnly stays sandbox-only even when split-view flags are passed")
    }

    func testPokiToolSpecsDeclareNoSandboxTools() {
        let poki = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false).map(\.name)
        XCTAssertTrue(Set(poki).isDisjoint(with: Self.museNames), "Default chat catalog is Poki and never declares sandbox tools")
        let explicitPoki = Harness.toolSpecs(inSplitView: false,
                                             includeScreenHistory: false,
                                             includeMuseSandbox: false,
                                             museOnly: false).map(\.name)
        XCTAssertTrue(Set(explicitPoki).isDisjoint(with: Self.museNames), "Poki never appends sandbox tools")
        XCTAssertTrue(poki.contains("do") && poki.contains("look"), "Poki keeps its phone tools")
    }

    func testMuseTaskInstructionsAreSandboxOnly() {
        let result = Harness.taskInstructions(for: "打开微信", museSandbox: true)
        let text = result.text
        XCTAssertTrue(result.notes.isEmpty, "Muse instructions attach no Poki memory notes")
        XCTAssertTrue(text.contains(MuseSandboxTools.instructions), "Muse instructions include the sandbox tool instructions")
        XCTAssertTrue(text.contains("/var/poki/workspace"))
        XCTAssertTrue(text.contains("Muse 沙箱"), "Muse identity is present")
        XCTAssertTrue(text.contains("只处理沙箱内任务"))
        for phone in ["do {", "find_app", "finish_task", "report_plan", "open_app",
                      "web_open", "screen_history", "hide_live_activity", "Use these iPhone bundle ids",
                      "bundle id", "look"] {
            XCTAssertFalse(text.contains(phone), "Muse instructions must not describe Poki phone tool: \(phone)")
        }
        let poki = Harness.taskInstructions(for: "打开微信", museSandbox: false).text
        XCTAssertTrue(poki.contains("find_app"), "Poki instructions still carry the phone tool guidance")
        XCTAssertFalse(poki.contains("你是 Muse 沙箱"))
    }

    // MARK: - Validation (fails before any guest process starts)

    func testInvalidArgumentsReturnErrorsWithoutStartingSandbox() async {
        let cases: [(name: String, arguments: [String: Any], expected: String)] = [
            ("shell_execute", [:], "'command' is required"),
            ("shell_execute", ["command": "   "], "non-empty"),
            ("shell_execute", ["command": "echo hi", "timeout": "soon"], "integer"),
            ("file_read", ["path": "relative.txt"], "absolute"),
            ("file_read", ["path": ""], "must not be empty"),
            ("file_read", ["path": "/tmp/file", "direction": "middle"], "head"),
            ("file_write", ["path": "/tmp/a\u{0}b", "content": "x"], "NUL"),
            ("file_write", ["path": "/tmp/file"], "'content' is required"),
            ("file_write", ["path": "/tmp/file", "content": "x", "append": "yes"], "boolean"),
            ("file_edit", ["path": "/tmp/file", "old_string": "", "new_string": "x"], "old_string"),
            ("file_edit", ["path": "/tmp/file", "old_string": "x"], "'new_string' is required"),
            ("file_edit", ["path": "/tmp/file", "old_string": "x", "new_string": "y", "replace_all": 1], "boolean"),
        ]
        for item in cases {
            let answer = await MuseSandboxTools.perform(name: item.name, arguments: item.arguments, session: "muse-sandbox-tests")
            guard let answer else {
                XCTFail("\(item.name) returned nil")
                continue
            }
            XCTAssertTrue(answer.isError, "\(item.name) should fail validation: \(answer.text)")
            XCTAssertTrue(answer.text.contains(item.expected), "\(item.name): expected '\(item.expected)' in \(answer.text)")
        }
        let unknown = await MuseSandboxTools.perform(name: "look", arguments: [:], session: "muse-sandbox-tests")
        XCTAssertNil(unknown, "Tools outside the Muse sandbox group must not be handled here")
    }

    // MARK: - Pure helpers

    func testHandlesOnlySandboxToolNames() {
        for name in Self.museNames { XCTAssertTrue(MuseSandboxTools.handles(name)) }
        XCTAssertFalse(MuseSandboxTools.handles("look"))
        XCTAssertFalse(MuseSandboxTools.handles("do"))
        XCTAssertEqual(MuseSandboxTools.workspaceSession, "muse-mode")
    }

    func testFileToolsRejectTraversalBeforeTouchingDisk() async {
        let cases: [(String, [String: Any])] = [
            ("file_read", ["path": "relative.txt"]),
            ("file_write", ["path": "/var/poki/workspace/../attachments/secret", "content": "x"]),
            ("file_edit", ["path": "/etc/../passwd", "old_string": "a", "new_string": "b"]),
            ("file_read", ["path": "/var/poki/workspace/a.txt\u{0}"]),
        ]
        for item in cases {
            let answer = await MuseSandboxTools.perform(name: item.0, arguments: item.1, session: "muse-sandbox-tests")
            guard let answer else { XCTFail("\(item.0) returned nil"); continue }
            XCTAssertTrue(answer.isError, "\(item.0) should reject \(item.1)")
            XCTAssertTrue(answer.text.contains("..") || answer.text.contains("absolute") || answer.text.contains("NUL"), answer.text)
        }
    }

    func testFileRoutesClassifyHostBucketsAndGuestPaths() {
        for path in ["/var/poki/workspace/a.txt", "/var/poki/app/Documents/a.txt", "/var/poki/files/a.txt", "/var/poki/shared/a.txt"] {
            XCTAssertEqual(MuseSandboxTools.fileRoute(for: path), .host, "\(path) is a host-mapped bucket")
        }
        for path in ["/etc/hosts", "/root/.profile", "/usr/local/bin/tool", "/var/poki/other/x"] {
            XCTAssertEqual(MuseSandboxTools.fileRoute(for: path), .guest, "\(path) is served through the guest shell")
        }
        XCTAssertEqual(MuseSandboxTools.fileRoute(for: "/var/poki/workspace/../attachments/secret"), .rejected("Error: 'path' must not contain '..' components."))
        if case .rejected(let message) = MuseSandboxTools.fileRoute(for: "/var/poki/app/../files/secret") {
            XCTAssertTrue(message.contains(".."), message)
        } else {
            XCTFail("parent traversal must be rejected")
        }
    }

    func testInstallToolsValidateArgumentsBeforeTouchingDisk() async {
        let cases: [(name: String, arguments: [String: Any], expected: String)] = [
            ("skill_install", [:], "'name' is required"),
            ("skill_install", ["path": "/etc/passwd"], "inside /var/poki/workspace"),
            ("skill_install", ["path": "/var/poki/workspace/../x/SKILL.md"], ".."),
            ("skill_install", ["name": "demo", "description": "d"], "'instructions' is required"),
            ("skill_remove", [:], "'name' is required"),
            ("skill_remove", ["name": "   "], "non-empty"),
            ("plugin_install", [:], "'path' is required"),
            ("plugin_install", ["path": "/etc/passwd"], "inside /var/poki/workspace"),
            ("plugin_install", ["path": "/var/poki/workspace/p.json", "enable": "yes"], "boolean"),
            ("plugin_enable", [:], "'id' is required"),
            ("plugin_enable", ["id": "demo", "enabled": 1], "boolean"),
        ]
        for item in cases {
            let answer = await MuseSandboxTools.perform(name: item.name, arguments: item.arguments, session: "muse-sandbox-tests")
            guard let answer else { XCTFail("\(item.name) returned nil"); continue }
            XCTAssertTrue(answer.isError, "\(item.name) should fail validation: \(answer.text)")
            XCTAssertTrue(answer.text.contains(item.expected), "\(item.name): expected '\(item.expected)' in \(answer.text)")
        }
    }

    func testShellQuoteEscapesSingleQuotes() {
        XCTAssertEqual(MuseSandboxTools.shellQuote("plain"), "'plain'")
        XCTAssertEqual(MuseSandboxTools.shellQuote(""), "''")
        XCTAssertEqual(MuseSandboxTools.shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(MuseSandboxTools.shellQuote("printf '%s' \"$HOME\" \\n"), "'printf '\\''%s'\\'' \"$HOME\" \\n'")
        XCTAssertEqual(MuseSandboxTools.shellQuote("line1\nline2"), "'line1\nline2'")
    }

    func testSliceReadAppliesOffsetLinesDirectionAndMaxLength() {
        let content = "l1\nl2\nl3\nl4\nl5"
        let head = MuseSandboxTools.sliceRead(content, offset: 2, lines: 2, maxLength: 15000, direction: "head", path: "/tmp/f")
        XCTAssertTrue(head.contains("showing lines 2-3 of 5"), head)
        XCTAssertTrue(head.hasSuffix("\nl2\nl3"), head)

        let tail = MuseSandboxTools.sliceRead(content, offset: 1, lines: 2, maxLength: 15000, direction: "tail", path: "/tmp/f")
        XCTAssertTrue(tail.contains("showing lines 4-5 of 5"), tail)
        XCTAssertTrue(tail.hasSuffix("\nl4\nl5"), tail)

        let truncatedHead = MuseSandboxTools.sliceRead("aaaa\nbbbb\ncccc", offset: 1, lines: nil, maxLength: 7, direction: "head", path: "/tmp/f")
        XCTAssertTrue(truncatedHead.contains("truncated at 7 chars"), truncatedHead)
        XCTAssertTrue(truncatedHead.contains("next_offset=2"), truncatedHead)
        XCTAssertTrue(truncatedHead.hasSuffix("\naaaa"), truncatedHead)

        let truncatedTail = MuseSandboxTools.sliceRead("aaaa\nbbbb\ncccc", offset: 1, lines: nil, maxLength: 7, direction: "tail", path: "/tmp/f")
        XCTAssertTrue(truncatedTail.contains("truncated at 7 chars"), truncatedTail)
        XCTAssertTrue(truncatedTail.contains("showing lines 3-3 of 3"), truncatedTail)
        XCTAssertTrue(truncatedTail.hasSuffix("\ncccc"), truncatedTail)
    }

    func testApplyEditRequiresUniqueMatchUnlessReplaceAll() {
        let missing = MuseSandboxTools.applyEdit(content: "abc", old: "z", new: "y", replaceAll: false, path: "/tmp/f")
        XCTAssertNil(missing.updated)
        XCTAssertTrue(missing.error?.contains("not found") ?? false)

        let duplicate = MuseSandboxTools.applyEdit(content: "x x", old: "x", new: "y", replaceAll: false, path: "/tmp/f")
        XCTAssertNil(duplicate.updated)
        XCTAssertEqual(duplicate.count, 2)
        XCTAssertTrue(duplicate.error?.contains("2 locations") ?? false)

        let all = MuseSandboxTools.applyEdit(content: "x x", old: "x", new: "y", replaceAll: true, path: "/tmp/f")
        XCTAssertEqual(all.updated, "y y")
        XCTAssertEqual(all.count, 2)
        XCTAssertNil(all.error)

        let single = MuseSandboxTools.applyEdit(content: "hello world", old: "world", new: "muse", replaceAll: false, path: "/tmp/f")
        XCTAssertEqual(single.updated, "hello muse")
        XCTAssertEqual(single.count, 1)
        XCTAssertNil(single.error)

        let emptyOld = MuseSandboxTools.applyEdit(content: "abc", old: "", new: "y", replaceAll: false, path: "/tmp/f")
        XCTAssertNil(emptyOld.updated)
        XCTAssertNotNil(emptyOld.error)
    }
}
