import Foundation
import XCTest
@testable import Poki

/// Strict mode routing: fixed Muse/Poki ignore opposite tags, Auto picks a concrete mode per
/// message (tags, then QuickRequest, then sandbox keywords, else the active mode), and the
/// stripped body is what the model receives.
@MainActor
final class ModeRoutingTests: XCTestCase {
    // MARK: - Tag parsing

    func testLeadingTagsAreCaseInsensitiveRepeatableAndStripped() {
        let cases: [(input: String, body: String, forced: PokiMode?)] = [
            ("@沙箱执行 列出工作区文件", "列出工作区文件", .muse),
            ("@poki执行 打开微信", "打开微信", .poki),
            ("@poki 执行 打开微信", "打开微信", .poki),
            ("@poki   执行 打开微信", "打开微信", .poki),
            ("@POKI open Calculator", "open Calculator", .poki),
            ("@Poki 执行 ls", "ls", .poki),
            ("@Sandbox ls", "ls", .muse),
            ("  @沙箱执行   @poki执行  mixed request ", "mixed request", .poki),
            ("@poki执行 @沙箱执行 linux", "linux", .muse),
            ("@沙箱执行", "", .muse),
            ("open WeChat", "open WeChat", nil),
            ("普通消息 @沙箱执行", "普通消息 @沙箱执行", nil),
            ("@pokimuse is not a routing tag", "@pokimuse is not a routing tag", nil),
            ("@sandboxed is not a routing tag", "@sandboxed is not a routing tag", nil),
        ]
        for item in cases {
            let parsed = ModeRouting.parse(item.input)
            XCTAssertEqual(parsed.body, item.body, item.input)
            XCTAssertEqual(parsed.forced, item.forced, item.input)
        }
    }

    // MARK: - Fixed modes

    func testFixedMuseIgnoresPokiTagAndQuickRequests() {
        let tagged = ModeRouting.resolve(preference: .muse, active: .muse, text: "@poki执行 打开微信")
        XCTAssertEqual(tagged.mode, .muse, "Muse preference stays Muse even with an opposite tag")
        XCTAssertEqual(tagged.body, "打开微信")
        XCTAssertEqual(tagged.explicit, .poki)

        let quick = ModeRouting.resolve(preference: .muse, active: .muse, text: "打开微信")
        XCTAssertEqual(quick.mode, .muse, "Muse never routes a quick open-app request to Poki")
        XCTAssertEqual(quick.body, "打开微信")

        let explicit = ModeRouting.resolve(preference: .muse, active: .muse, text: "@poki执行 打开设置")
        XCTAssertEqual(explicit.mode, .muse)
        XCTAssertEqual(explicit.body, "打开设置")
    }

    func testFixedPokiIgnoresSandboxTagAndKeywords() {
        let tagged = ModeRouting.resolve(preference: .poki, active: .poki, text: "@沙箱执行 ls")
        XCTAssertEqual(tagged.mode, .poki, "Poki preference stays Poki even with an opposite tag")
        XCTAssertEqual(tagged.body, "ls")
        XCTAssertEqual(tagged.explicit, .muse)

        let keyword = ModeRouting.resolve(preference: .poki, active: .poki, text: "在终端运行 python 脚本")
        XCTAssertEqual(keyword.mode, .poki, "Poki never routes sandbox keywords to Muse")
        XCTAssertEqual(keyword.body, "在终端运行 python 脚本")

        let quick = ModeRouting.resolve(preference: .poki, active: .poki, text: "打开微信")
        XCTAssertEqual(quick.mode, .poki)
    }

    // MARK: - Auto routing

    func testAutoExplicitTagsWinOverQuickRequestsAndKeywords() {
        let sandbox = ModeRouting.resolve(preference: .auto, active: .poki, text: "@沙箱执行 打开微信")
        XCTAssertEqual(sandbox.mode, .muse, "@沙箱执行 forces Muse even for an open-app request")
        XCTAssertEqual(sandbox.body, "打开微信")
        XCTAssertEqual(sandbox.explicit, .muse)

        let poki = ModeRouting.resolve(preference: .auto, active: .muse, text: "@poki执行 列出 /var/poki/workspace 文件")
        XCTAssertEqual(poki.mode, .poki, "@poki执行 forces Poki even for sandbox keywords")
        XCTAssertEqual(poki.body, "列出 /var/poki/workspace 文件")
        XCTAssertEqual(poki.explicit, .poki)

        let spaced = ModeRouting.resolve(preference: .auto, active: .poki, text: "@poki 执行 打开微信")
        XCTAssertEqual(spaced.mode, .poki)
        XCTAssertEqual(spaced.body, "打开微信")
    }

    func testAutoQuickRequestOpenWeChatRoutesToPoki() {
        XCTAssertNotNil(QuickRequest.match("打开微信"), "Fixture: 打开微信 must be a quick open request")
        let route = ModeRouting.resolve(preference: .auto, active: .muse, text: "打开微信")
        XCTAssertEqual(route.mode, .poki, "A quick open-app request runs only on Poki automation")
        XCTAssertEqual(route.body, "打开微信")
        XCTAssertNil(route.explicit)

        let english = ModeRouting.resolve(preference: .auto, active: .muse, text: "open Calculator")
        XCTAssertEqual(english.mode, .poki)
    }

    func testAutoSandboxKeywordsRouteToMuse() {
        let texts = [
            "在 linux 里看看",
            "进入沙箱",
            "打开终端",
            "run a shell command",
            "运行命令 ls",
            "看看这个文件",
            "写个脚本",
            "run python",
            "编译一下",
            "git status",
            "列出目录",
            "check the workspace",
            "ls /var/log",
            "/var/poki/workspace 里有什么",
            "poki 沙箱",
        ]
        for text in texts {
            let route = ModeRouting.resolve(preference: .auto, active: .poki, text: text)
            XCTAssertEqual(route.mode, .muse, "Expected sandbox keyword routing for: \(text)")
            XCTAssertEqual(route.body, text)
        }
    }

    func testAutoKeepsActiveWithoutTagQuickRequestOrKeyword() {
        let activePoki = ModeRouting.resolve(preference: .auto, active: .poki, text: "今天天气怎么样")
        XCTAssertEqual(activePoki.mode, .poki)
        XCTAssertNil(activePoki.explicit)

        let activeMuse = ModeRouting.resolve(preference: .auto, active: .muse, text: "帮我写一首诗")
        XCTAssertEqual(activeMuse.mode, .muse)
        XCTAssertNil(activeMuse.explicit)

        let taggedBody = ModeRouting.resolve(preference: .auto, active: .poki, text: "@沙箱执行 帮我写一首诗")
        XCTAssertEqual(taggedBody.mode, .muse)
        XCTAssertEqual(taggedBody.body, "帮我写一首诗")
    }

    func testAutoUsesInjectedQuickMatcher() {
        let route = ModeRouting.resolve(preference: .auto, active: .poki, text: "do the special thing",
                                        quickMatch: { $0 == "do the special thing" ? .version : nil })
        XCTAssertEqual(route.mode, .poki)
        let sandbox = ModeRouting.resolve(preference: .auto, active: .muse, text: "special linux",
                                          quickMatch: { _ in nil })
        XCTAssertEqual(sandbox.mode, .muse)
    }

    // MARK: - ModeController applyActive

    func testApplyActiveOnlyWorksInAutoAndKeepsPreference() throws {
        let storage = try IsolatedTestStorage(prefix: "mode-routing")
        defer { try? storage.reset() }
        storage.defaults.set(PokiMode.auto.rawValue, forKey: ModeController.Keys.preference)
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil },
                                        relayProbe: { _ in RelayProbeOutcome(reachable: false, version: nil, detail: "offline") })
        XCTAssertEqual(controller.preference, .auto)
        XCTAssertEqual(controller.active, .poki)

        let logStart = AppLog.shared.lines.count
        controller.applyActive(.muse)
        XCTAssertEqual(controller.active, .muse, "Auto routing switches the active mode for the turn")
        XCTAssertEqual(controller.preference, .auto, "Auto routing never changes the saved preference")
        XCTAssertEqual(storage.defaults.string(forKey: ModeController.Keys.preference), "auto", "Preference is not persisted as the routed mode")
        XCTAssertTrue(AppLog.shared.lines.dropFirst(logStart).contains { $0.contains("auto routed:") && $0.contains("active=muse") },
                      "Auto routing logs the routed mode")

        controller.applyActive(.auto)
        XCTAssertEqual(controller.active, .muse, "Auto is not a concrete routed mode")

        controller.applyActive(.poki)
        XCTAssertEqual(controller.active, .poki)
        XCTAssertEqual(controller.preference, .auto)
    }

    func testApplyActiveIsIgnoredOutsideAuto() throws {
        let storage = try IsolatedTestStorage(prefix: "mode-routing-fixed")
        defer { try? storage.reset() }
        let controller = ModeController(defaults: storage.defaults, modelAsk: { _ in nil },
                                        relayProbe: { _ in RelayProbeOutcome(reachable: false, version: nil, detail: "offline") })
        controller.select(.muse)
        let logStart = AppLog.shared.lines.count
        controller.applyActive(.poki)
        XCTAssertEqual(controller.preference, .muse)
        XCTAssertEqual(controller.active, .muse, "Fixed Muse ignores auto routing")
        XCTAssertFalse(AppLog.shared.lines.dropFirst(logStart).contains { $0.contains("auto routed:") })

        controller.select(.poki)
        controller.applyActive(.muse)
        XCTAssertEqual(controller.preference, .poki)
        XCTAssertEqual(controller.active, .poki, "Fixed Poki ignores auto routing")
    }

    // MARK: - Muse carry-over isolation (P2)

    func testMuseSkipsSavedTaskContinuation() {
        XCTAssertFalse(ChatTurnCarryover.resolvesContinuation(museActive: true, again: false, replyRequestID: nil,
                                                               kind: .poki, hasThumbnails: false, hasLastImages: false),
                       "Muse Sandbox skips ChatContinuation.resolve so an old Poki task is never resumed")
        XCTAssertTrue(ChatTurnCarryover.resolvesContinuation(museActive: false, again: false, replyRequestID: nil,
                                                              kind: .poki, hasThumbnails: false, hasLastImages: false))
        XCTAssertFalse(ChatTurnCarryover.resolvesContinuation(museActive: false, again: true, replyRequestID: nil,
                                                               kind: .poki, hasThumbnails: false, hasLastImages: false))
        XCTAssertFalse(ChatTurnCarryover.resolvesContinuation(museActive: false, again: false, replyRequestID: UUID(),
                                                               kind: .poki, hasThumbnails: false, hasLastImages: false))
        XCTAssertFalse(ChatTurnCarryover.resolvesContinuation(museActive: false, again: false, replyRequestID: nil,
                                                               kind: .handoff, hasThumbnails: false, hasLastImages: false))
        XCTAssertFalse(ChatTurnCarryover.resolvesContinuation(museActive: false, again: false, replyRequestID: nil,
                                                               kind: .poki, hasThumbnails: true, hasLastImages: false))
        XCTAssertNil(ChatTurnCarryover.resumedTask(museActive: true, candidate: "old Poki task"))
        XCTAssertEqual(ChatTurnCarryover.resumedTask(museActive: false, candidate: "old Poki task"), "old Poki task")
    }

    func testMuseDropsOldPokiContextAndContinuationFromInstructions() {
        let restored = "Old Poki tool result: opened Calculator"
        let continuation = "Recheck the current screen and continue."
        let connector = Harness.connectorInstructions(["Notion"]) ?? ""
        XCTAssertFalse(connector.isEmpty)

        let muse = ChatTurnCarryover.instructionSections(museActive: true, context: "Muse instructions",
                                                         restoredContext: restored, continuation: continuation,
                                                         connector: connector)
        XCTAssertEqual(muse, "Muse instructions")
        XCTAssertFalse(muse.contains("Old Poki tool result"))
        XCTAssertFalse(muse.contains("Recheck the current screen"))
        XCTAssertFalse(muse.contains("Connectors in use"))

        let poki = ChatTurnCarryover.instructionSections(museActive: false, context: "Poki instructions",
                                                         restoredContext: restored, continuation: continuation,
                                                         connector: connector)
        XCTAssertTrue(poki.hasPrefix("Poki instructions\n\n\(restored)\n\n\(continuation)\n\nConnectors in use: Notion"), poki)
    }

    func testPureTagBodyStaysEmptyForModelAndPicturePaths() {
        let pure = ModeRouting.resolve(preference: .auto, active: .poki, text: "@沙箱执行")
        XCTAssertEqual(pure.mode, .muse)
        XCTAssertEqual(pure.body, "")
        XCTAssertEqual(ChatTurnText.modelText(pure), "", "A pure routing tag is not passed back to the model")
        let picturesOnly = "(The owner sent the attached pictures without a message.)"
        XCTAssertEqual(ChatTurnText.loopPrompt(for: "", picturesOnly: picturesOnly), picturesOnly,
                       "Empty bodies still use the existing pictures-only prompt path")
        XCTAssertEqual(ChatTurnText.loopPrompt(for: "list files", picturesOnly: picturesOnly), "list files")
        let tagged = ModeRouting.resolve(preference: .auto, active: .muse, text: "@poki执行 打开微信")
        XCTAssertEqual(ChatTurnText.modelText(tagged), "打开微信")
        let empty = ModeRouting.resolve(preference: .muse, active: .muse, text: "")
        XCTAssertEqual(ChatTurnText.modelText(empty), "", "Empty text (for example pictures only) stays empty")
    }
}
