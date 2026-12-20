// CrossModeAccessTests.swift
// The per-turn access matrix (fixed Poki, fixed Muse, Auto) and the helpers the chat, the
// harness and the app model gate on. No test touches the phone or the sandbox.
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class CrossModeAccessTests: XCTestCase {
    // MARK: - The access matrix

    func testAccessMatrixDecidesDomainsFromThePreferenceOnly() {
        let cases: [(preference: PokiMode, active: PokiMode, phone: Bool, sandbox: Bool)] = [
            (.auto, .poki, true, true),
            (.auto, .muse, true, true),
            (.poki, .poki, true, false),
            (.poki, .muse, true, false),
            (.muse, .muse, false, true),
            (.muse, .poki, false, true),
        ]
        for one in cases {
            let access = CrossModeAccess(preference: one.preference, active: one.active)
            let label = "preference=\(one.preference.rawValue) active=\(one.active.rawValue)"
            XCTAssertEqual(access.allowsPhoneTools, one.phone, label)
            XCTAssertEqual(access.allowsSandboxTools, one.sandbox, label)
            XCTAssertEqual(access.isCrossMode, one.preference == .auto, label)
            XCTAssertEqual(access.isPhoneOnly, one.phone && !one.sandbox, label)
            XCTAssertEqual(access.isSandboxOnly, one.sandbox && !one.phone, label)
            XCTAssertEqual(access.allows(.phone), one.phone, label)
            XCTAssertEqual(access.allows(.sandbox), one.sandbox, label)
        }
    }

    // MARK: - Both directions in one Auto turn

    func testAutoAllowsPhoneAndSandboxToolsInEitherOrder() {
        let auto = CrossModeAccess(preference: .auto, active: .poki)
        XCTAssertTrue(auto.allows(toolName: "do"), "a phone tool is declared and allowed")
        XCTAssertTrue(auto.allows(toolName: "shell_execute"), "a sandbox tool is declared and allowed")
        XCTAssertTrue(auto.allowsAll(toolNames: ["do", "shell_execute"]), "phone then sandbox")
        XCTAssertTrue(auto.allowsAll(toolNames: ["shell_execute", "file_read", "do"]), "sandbox then phone")

        let muse = CrossModeAccess(preference: .muse, active: .muse)
        XCTAssertFalse(muse.allows(toolName: "do"))
        XCTAssertFalse(muse.allowsAll(toolNames: ["do", "shell_execute"]))
        XCTAssertTrue(muse.allowsAll(toolNames: ["shell_execute", "file_read"]))

        let poki = CrossModeAccess(preference: .poki, active: .poki)
        XCTAssertTrue(poki.allows(toolName: "do"))
        XCTAssertFalse(poki.allows(toolName: "shell_execute"))
        XCTAssertFalse(poki.allowsAll(toolNames: ["do", "shell_execute"]))
    }

    // MARK: - Tool declarations match the access

    func testDeclaredToolsMatchTheAccess() {
        let sandboxNames = Set(MuseSandboxTools.activeToolNames)
        XCTAssertFalse(sandboxNames.isEmpty)

        let auto = CrossModeAccess(preference: .auto, active: .muse)
        let autoNames = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false,
                                          includeMuseSandbox: auto.allowsSandboxTools,
                                          museOnly: auto.isSandboxOnly).map(\.name)
        XCTAssertTrue(autoNames.contains("do"), "Auto keeps Poki's phone catalog")
        XCTAssertTrue(sandboxNames.isSubset(of: Set(autoNames)), "Auto declares every sandbox tool")

        let poki = CrossModeAccess(preference: .poki, active: .poki)
        let pokiNames = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false,
                                          includeMuseSandbox: poki.allowsSandboxTools,
                                          museOnly: poki.isSandboxOnly).map(\.name)
        XCTAssertTrue(pokiNames.contains("do"))
        XCTAssertTrue(Set(pokiNames).isDisjoint(with: sandboxNames), "fixed Poki declares no sandbox tool")

        let muse = CrossModeAccess(preference: .muse, active: .muse)
        let museNames = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false,
                                          includeMuseSandbox: muse.allowsSandboxTools,
                                          museOnly: muse.isSandboxOnly).map(\.name)
        XCTAssertEqual(Set(museNames), sandboxNames, "fixed Muse declares only its sandbox tools")
    }

    // MARK: - Split View planning follows the phone domain

    func testSplitViewPlanningFollowsPhoneAccess() {
        let apps = ["com.apple.mobilesafari", "com.apple.mobilenotes"]
        XCTAssertTrue(ChatModel.plansSplitView(allowsPhoneTools: true, inSplitView: false, namedApps: apps))
        XCTAssertFalse(ChatModel.plansSplitView(allowsPhoneTools: false, inSplitView: false, namedApps: apps))
        XCTAssertFalse(ChatModel.plansSplitView(allowsPhoneTools: true, inSplitView: true, namedApps: apps))
        XCTAssertFalse(ChatModel.plansSplitView(allowsPhoneTools: true, inSplitView: false, namedApps: [apps[0]]))
        let autoRoutedMuse = CrossModeAccess(preference: .auto, active: .muse)
        XCTAssertTrue(ChatModel.plansSplitView(allowsPhoneTools: autoRoutedMuse.allowsPhoneTools,
                                               inSplitView: false, namedApps: apps),
                      "Auto routed to Muse still has the phone domain")
    }

    // MARK: - The app model's phone gate

    func testAppModelPhoneGateFollowsAccess() {
        let muse = CrossModeAccess(preference: .muse, active: .muse)
        let auto = CrossModeAccess(preference: .auto, active: .muse)
        let poki = CrossModeAccess(preference: .poki, active: .poki)
        for name in ["do", "look", "get_screenshot", "find_app", "ask_user", "report_plan"] {
            XCTAssertEqual(AppModel.museRefusal(for: name, access: muse)?.isError, true, name)
            XCTAssertNil(AppModel.museRefusal(for: name, access: auto), "Auto never refuses a phone tool: \(name)")
            XCTAssertNil(AppModel.museRefusal(for: name, access: poki), name)
        }
        for name in ["status", "skills", "routines", "screen_history"] {
            XCTAssertNil(AppModel.museRefusal(for: name, access: muse), name)
        }
    }

    // MARK: - Instructions

    func testAutoInstructionsAppendSandboxToolsWithoutTheMuseIdentity() {
        let task = "打开微信，然后把结果写进沙箱文件"
        let auto = Harness.taskInstructions(for: task, crossMode: true).text
        XCTAssertTrue(auto.contains("find_app"), "Poki's phone guidance stays")
        XCTAssertTrue(auto.contains(MuseSandboxTools.instructions), "the sandbox tool instructions are appended")
        XCTAssertFalse(auto.contains(Harness.museSandboxIdentity), "the Muse identity never replaces Poki's")

        let poki = Harness.taskInstructions(for: task).text
        XCTAssertFalse(poki.contains(MuseSandboxTools.instructions), "fixed Poki adds no sandbox instructions")

        let muse = Harness.taskInstructions(for: task, museSandbox: true).text
        XCTAssertTrue(muse.contains(Harness.museSandboxIdentity))
        XCTAssertTrue(muse.contains(MuseSandboxTools.instructions))
    }
}
