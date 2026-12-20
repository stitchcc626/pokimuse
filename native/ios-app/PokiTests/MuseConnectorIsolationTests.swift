import Foundation
import PiSwiftAI
import PiSwiftAgent
import XCTest
@testable import Poki

/// Connector isolation between the two strict modes. Muse Sandbox turns never mention, prepare,
/// declare or describe connector tools (their AgentTools call MCP directly, bypassing performCall);
/// Poki Automation keeps connectors as before.
@MainActor
final class MuseConnectorIsolationTests: XCTestCase {
    private static let sandboxNames: Set<String> = ["shell_execute", "file_read", "file_write", "file_edit",
                                                     "skill_install", "skill_list", "skill_remove",
                                                     "plugin_install", "plugin_list", "plugin_enable"]

    private func fakeConnectorTool(_ name: String = "notion__search") -> AgentTool {
        AgentTool(label: "Search", name: name, description: "[Notion connector] Search",
                  parameters: ["type": AnyCodable("object")]) { _, _, _, _ in
            AgentToolResult(content: [.text(TextContent(text: "ok"))])
        }
    }

    func testMuseNeverMentionsPreparesDeclaresOrDescribesConnectors() async {
        var mentionedCalls = 0
        var prepareCalls = 0
        var toolsCalls = 0
        var connectedCalls = 0
        let account = UUID()
        let resolved = await ChatTurnConnectors.resolve(
            museActive: true,
            splitSession: nil,
            message: "@Notion search my workspace for notes",
            mentioned: { _ in mentionedCalls += 1; return [account] },
            prepare: { _ in prepareCalls += 1 },
            tools: { _, _ in toolsCalls += 1; return [self.fakeConnectorTool()] },
            clear: { _, _, _ in false },
            connectedNames: { connectedCalls += 1; return ["Notion"] })

        XCTAssertTrue(resolved.tools.isEmpty, "Muse Sandbox declares no connector tools")
        XCTAssertNil(resolved.instructions, "Muse Sandbox adds no connector instructions")
        XCTAssertEqual(mentionedCalls, 0, "Muse Sandbox never scans the message for @connectors")
        XCTAssertEqual(prepareCalls, 0, "Muse Sandbox never prepares MCP connector accounts")
        XCTAssertEqual(toolsCalls, 0, "Muse Sandbox never builds connector AgentTools")
        XCTAssertEqual(connectedCalls, 0)

        let specs = Harness.toolSpecs(inSplitView: false,
                                      includeScreenHistory: false,
                                      includeMemoryAttribution: true,
                                      includeAskUser: true,
                                      resultCardMode: .all,
                                      museOnly: true).map(\.name)
        let finalNames = specs + resolved.tools.map(\.name)
        XCTAssertEqual(finalNames.count, MuseSandboxTools.specs.count, "Final Muse tool list is strictly the sandbox tools")
        XCTAssertEqual(Set(finalNames), Self.sandboxNames)
        XCTAssertFalse(finalNames.contains("notion__search"))
        XCTAssertFalse(finalNames.contains("do"))
        XCTAssertFalse(finalNames.contains("look"))
    }

    func testPokiKeepsConnectorToolsAndInstructions() async throws {
        var mentionedMessages: [String] = []
        var preparedAccounts: Set<UUID> = []
        var toolsCalls = 0
        var connectedCalls = 0
        let account = UUID()
        let resolved = await ChatTurnConnectors.resolve(
            museActive: false,
            splitSession: nil,
            message: "@Notion find the project notes",
            mentioned: { message in mentionedMessages.append(message); return [account] },
            prepare: { accounts in preparedAccounts = accounts },
            tools: { accounts, _ in
                toolsCalls += 1
                XCTAssertEqual(accounts, Set([account]))
                return [self.fakeConnectorTool()]
            },
            clear: { _, _, _ in false },
            connectedNames: { connectedCalls += 1; return ["Notion"] })

        XCTAssertEqual(resolved.tools.map(\.name), ["notion__search"], "Poki keeps connector tools")
        let instructions = try XCTUnwrap(resolved.instructions)
        XCTAssertTrue(instructions.contains("Connectors in use: Notion"), "Poki describes its connectors")
        XCTAssertEqual(mentionedMessages, ["@Notion find the project notes"])
        XCTAssertEqual(preparedAccounts, Set([account]))
        XCTAssertEqual(toolsCalls, 1)
        XCTAssertEqual(connectedCalls, 1)

        let pokiSpecs = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false).map(\.name)
        XCTAssertTrue(Set(pokiSpecs).isDisjoint(with: Self.sandboxNames), "Poki never declares sandbox tools")
        XCTAssertTrue(pokiSpecs.contains("do") && pokiSpecs.contains("look"))
        let finalNames = pokiSpecs + resolved.tools.map(\.name)
        XCTAssertTrue(finalNames.contains("notion__search"))
    }

    func testPokiSplitViewStillMentionsAndPreparesButDeclaresNoConnectorTools() async {
        var mentionedCalls = 0
        var prepareCalls = 0
        var toolsCalls = 0
        let resolved = await ChatTurnConnectors.resolve(
            museActive: false,
            splitSession: "split-session",
            message: "open Photos and Notes",
            mentioned: { _ in mentionedCalls += 1; return [] },
            prepare: { _ in prepareCalls += 1 },
            tools: { _, _ in toolsCalls += 1; return [self.fakeConnectorTool()] },
            clear: { _, _, _ in false },
            connectedNames: { ["Notion"] })

        XCTAssertTrue(resolved.tools.isEmpty)
        XCTAssertNil(resolved.instructions)
        XCTAssertEqual(mentionedCalls, 1)
        XCTAssertEqual(prepareCalls, 1)
        XCTAssertEqual(toolsCalls, 0, "Split View declares no connector tools, as before")
    }
}