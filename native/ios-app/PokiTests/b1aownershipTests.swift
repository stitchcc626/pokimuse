//
//  b1aownershipTests.swift
//  PokiTests
//
//  Regression tests for the Batch 1 fixes in the ownership area: GA-004 (Muse Sandbox
//  never plans or runs an iPhone tool), GA-006 (a failed model request is scrubbed
//  before the chat shows or saves it), GA-012 (each conversation owns its sandbox
//  commands and Stop ends only this turn's cards) and GA-016 (one set of memory
//  actions for the chat's queue and the commit).
//

import Foundation
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class B1AOwnershipTests: XCTestCase {
    // MARK: - GA-004: Muse never plans or runs an iPhone tool

    func testMuseNeverPlansSplitViewEvenWhenTwoAppsAreNamed() {
        let apps = ["com.apple.mobilesafari", "com.apple.mobilenotes"]
        XCTAssertFalse(ChatModel.plansSplitView(museActive: true, inSplitView: false, namedApps: apps),
                       "Muse Sandbox never opens iPhone apps, so it never plans Split View")
        XCTAssertTrue(ChatModel.plansSplitView(museActive: false, inSplitView: false, namedApps: apps))
        XCTAssertFalse(ChatModel.plansSplitView(museActive: false, inSplitView: false, namedApps: [apps[0]]))
        XCTAssertFalse(ChatModel.plansSplitView(museActive: false, inSplitView: true, namedApps: apps))
    }

    func testMuseModeGateStopsEveryPhoneTool() {
        for name in ["do", "look", "get_screenshot", "find_app", "ask_user", "report_plan"] {
            XCTAssertEqual(AppModel.museRefusal(for: name, museActive: true)?.isError, true, name)
        }
        for name in ["status", "skills", "routines", "screen_history"] {
            XCTAssertNil(AppModel.museRefusal(for: name, museActive: true), name)
        }
        XCTAssertNil(AppModel.museRefusal(for: "do", museActive: false),
                     "Poki mode keeps the phone tools")
    }

    // MARK: - GA-006: a failed request's text is scrubbed before it is shown or saved

    func testAFailedModelRequestIsScrubbedOfItsKey() {
        let key = "sk-ant-api03-abcdef0123456789"
        let raw = "401 Unauthorized: Authorization: Bearer \(key); retry https://api.example.com/v1?api_key=\(key)"
        let scrubbed = LocalModelErrorDiagnosticLog.scrubErrorText(raw, apiKey: key)
        XCTAssertFalse(scrubbed.contains(key), "the chat entry and the saved session never carry the key")
        XCTAssertTrue(scrubbed.contains("[redacted]"))
    }

    func testABearerTokenIsScrubbedEvenWithoutTheKey() {
        let token = "sk-live-0123456789abcdef"
        let scrubbed = LocalModelErrorDiagnosticLog.scrubErrorText("request failed: Authorization: Bearer \(token)")
        XCTAssertFalse(scrubbed.contains(token))
    }

    // MARK: - GA-012: per-conversation owner, Stop scoped to the turn

    func testEachChatOwnsItsSandboxCommandsApartFromTheTerminal() {
        let a = ChatModel.ownerTag(for: UUID())
        let b = ChatModel.ownerTag(for: UUID())
        XCTAssertNotEqual(a, b, "two conversations never share an owner")
        XCTAssertNotEqual(a, LinuxSandbox.terminalOwner, "the terminal keeps its own owner")
        XCTAssertTrue(LinuxSandbox.cancels(owner: a, command: a))
        XCTAssertFalse(LinuxSandbox.cancels(owner: a, command: LinuxSandbox.terminalOwner))
        XCTAssertFalse(LinuxSandbox.cancels(owner: LinuxSandbox.terminalOwner, command: a))
    }

    func testStopEndsOnlyThisTurnsCardsAndLeavesTheTerminalsCommandRunning() {
        let runtime = MuseSandboxRuntime(readiness: .ready)
        runtime.startThinking()
        let tool = runtime.startActivity(title: "List files", toolName: "shell_execute", command: "ls")
        let manual = runtime.startManualCommand(command: "apk add git")

        runtime.resetForStop()

        XCTAssertNotNil(runtime.timeline.first { $0.token == tool }?.endedAt,
                        "the chat's own card ends at Stop")
        XCTAssertNil(runtime.timeline.first { $0.token == manual }?.endedAt,
                     "the terminal's manual command is not frozen by a chat Stop")
        runtime.finishCommand(token: manual)
        XCTAssertNotNil(runtime.timeline.first { $0.token == manual }?.endedAt,
                        "its own finish still stamps the real end")
    }

    // MARK: - GA-016: the chat queues exactly the actions the commit accepts

    func testEveryMemoryActionTheChatQueuesIsOneTheCommitAccepts() {
        for action in ["save", "remember", "write_page"] {
            XCTAssertTrue(TaskMemoryWrite.actions.contains(action), action)
            let write = TaskMemoryWrite(arguments: "{\"action\":\"\(action)\"}", optional: false)
            XCTAssertNotNil(write.actionArguments, action)
        }
        XCTAssertNil(TaskMemoryWrite(arguments: "{\"action\":\"forget\"}", optional: false).actionArguments)
    }
}
