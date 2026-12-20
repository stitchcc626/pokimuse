import PokiCore
import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class HealthLoopbackTests: XCTestCase {
    private var hostLocalization: HostLocalizationSnapshot!
    private var storage: IsolatedTestStorage!

    override func setUp() async throws {
        hostLocalization = HostLocalizationSnapshot.capture()
        storage = try IsolatedTestStorage(prefix: "health-loopback")
    }

    override func tearDown() async throws {
        hostLocalization.restore()
        hostLocalization.assertUnchanged()
        if let storage {
            self.storage = nil
            try storage.tearDown()
        }
    }

    private func resetIsolatedState() throws {
        try storage.reset()
    }

    private func makeModel(
        imageMounted: @escaping () -> Bool = { false },
        localVPNAvailable: Bool? = nil,
        storage: PokiStorage? = nil
    ) -> AppModel {
        let model = TestAppFactory.makeApp(
            automation: FakeAutomation(),
            imageMounted: imageMounted,
            localVPNAvailable: localVPNAvailable,
            storage: storage ?? self.storage.storage
        )
        model.setup.runnerInstalled = true
        model.setup.developerMode = true
        model.setup.uiAutomation = true
        return model
    }

    /// 3. Stale loopback/tunnel `problem` and `tunnelAttention` must automatically clear once
    /// `loopback.isWorking` becomes true or the user switches to an external connection, while
    /// preserving unrelated problems. Both `PokiDetailsView` and `SetupSettingsPage`
    /// must stop showing the stale loopback banner after recovery.
    func testWorkingLoopbackClearsStaleLoopbackProblemAndTunnelAttention() async throws {
        AppLocalization.shared.preference = "zh-Hans"
        ModelKeys.setCustomURL("http://127.0.0.1:9/v1", in: storage.storage)
        ModelKeys.setCustomModel("fake-model", in: storage.storage)
        ModelKeys.setSelectedProvider(.custom, in: storage.storage)

        let model = makeModel()
        defer { model.stopSession() }

        // Launch race: startSession runs while setup.loopback == .none and loopback is still .checking.
        model.setup.loopback = .none
        model.startSession()
        XCTAssertEqual(model.problem, "Choose and enable a local connection first (Setup).")
        XCTAssertTrue(Issue.current(model).contains { $0.id == "problem" })

        // External proxy answers 10.7.0.1.
        model.loopback.simulate(.working(ms: 1591))
        XCTAssertEqual(model.setup.loopback, .proxy)
        XCTAssertNil(model.problem, "working loopback must clear stale local-connection problem")
        XCTAssertFalse(Issue.current(model).contains { $0.id == "problem" || $0.id == "loopback" },
                       "Settings issues must not retain stale loopback problem once 10.7.0.1 answers")

        let recoveredDetails = try await renderedLabels(
            of: PokiDetailsView(openSetup: {}, path: .constant(NavigationPath())),
            model: model,
            waitFor: { $0.contains { $0.contains("外部连接") } }
        )
        XCTAssertFalse(recoveredDetails.contains { $0.contains("需要处理") || $0.contains("选择并开启本地连接") },
                       "PokiDetailsView must not show stale loopback issue after recovery: \(recoveredDetails)")

        let recoveredSetup = try await renderedLabels(
            of: NavigationStack { SetupSettingsPage(path: .constant(NavigationPath())) },
            model: model,
            waitFor: { $0.contains { $0.contains("自动化") } }
        )
        XCTAssertFalse(recoveredSetup.contains { $0.contains("选择并开启本地连接") || $0.contains("内置本地连接已关闭") },
                       "SetupSettingsPage must not show stale loopback footer after recovery: \(recoveredSetup)")

        // Another-VPN tunnelAttention set while loopback is down must clear once external loopback works.
        model.loopback.simulate(.off)
        let vpnMessage = "Another VPN appears to be on, so Poki did not turn its local connection back on. Turn that VPN off and tap Enable Local Connection, or choose an external connection in Setup."
        model.tunnel.onAttention?(vpnMessage)
        XCTAssertEqual(model.problem, vpnMessage)
        XCTAssertTrue(Issue.current(model).contains { $0.id == "problem" })

        model.loopback.simulate(.working(ms: 1591))
        XCTAssertNil(model.problem, "working loopback must clear stale tunnelAttention")
        XCTAssertFalse(Issue.current(model).contains { $0.id == "problem" || $0.id == "loopback" })

        // A late tunnelAttention while external loopback is already working must not resurrect the error.
        model.tunnel.onAttention?(vpnMessage)
        XCTAssertNil(model.problem, "late tunnelAttention must not overwrite working external loopback")

        // Switching to external connection while down also clears built-in tunnelAttention.
        model.loopback.simulate(.off)
        model.tunnel.onAttention?(vpnMessage)
        XCTAssertEqual(model.problem, vpnMessage)
        model.chooseConnection(.proxy)
        XCTAssertNil(model.problem, "choosing external proxy must clear built-in VPN attention")

    }

    /// 4. External proxy working (including test-signed external builds with `local VPN: unavailable`
    /// and builds where built-in tunnel previously failed) or `canStartTasks` via `local_ddi` must not
    /// false-report loopback or stale built-in tunnel errors in `Issue.current`, `PokiDetailsView`,
    /// `SetupSettingsPage`, or `SetupStepPage(step: .loopback)`.
    func testWorkingExternalLoopbackHidesStaleBuiltInTunnelErrorAndExternalBuildIssues() async throws {
        AppLocalization.shared.preference = "zh-Hans"
        ModelKeys.setCustomURL("http://127.0.0.1:9/v1", in: storage.storage)
        ModelKeys.setCustomModel("fake-model", in: storage.storage)
        ModelKeys.setSelectedProvider(.custom, in: storage.storage)

        // External build (`local VPN: unavailable`): stale `.builtIn` with working external proxy
        // must auto-migrate to `.proxy` and show clean Settings and Setup UI.
        let externalBuildModel = makeModel(localVPNAvailable: false)
        defer { externalBuildModel.stopSession() }
        externalBuildModel.setup.loopback = .builtIn
        externalBuildModel.loopback.simulate(.working(ms: 1591))
        externalBuildModel.startSession(reconnectLocal: false)

        XCTAssertEqual(externalBuildModel.setup.loopback, .proxy)
        XCTAssertTrue(externalBuildModel.sessionOn, "working external loopback must allow session start")
        XCTAssertNil(externalBuildModel.problem, "working external loopback must not set a local connection problem")
        XCTAssertEqual(Health.loopback(externalBuildModel).word, "开启")
        XCTAssertFalse(Issue.current(externalBuildModel).contains { $0.id == "problem" || $0.id == "loopback" || $0.id == "proxy" })

        let externalDetailsLabels = try await renderedLabels(
            of: PokiDetailsView(openSetup: {}, path: .constant(NavigationPath())),
            model: externalBuildModel,
            waitFor: { $0.contains { $0.contains("外部连接") } }
        )
        XCTAssertFalse(externalDetailsLabels.contains { $0.contains("需要处理") || $0.contains("本地连接已关闭") },
                       "PokiDetailsView must not show loopback error on working external build: \(externalDetailsLabels)")

        let externalSetupLabels = try await renderedLabels(
            of: NavigationStack { SetupSettingsPage(path: .constant(NavigationPath())) },
            model: externalBuildModel,
            waitFor: { $0.contains { $0.contains("自动化") } }
        )
        XCTAssertFalse(externalSetupLabels.contains { $0.contains("内置本地连接已关闭") || $0.contains("选择并开启本地连接") },
                       "SetupSettingsPage must not show loopback error on working external build: \(externalSetupLabels)")

        // Built-in build (`tunnel.available == true`) with persisted `.builtIn` whose tunnel failed:
        // once external proxy loopback answers 10.7.0.1, `loopbackChanged` must migrate `setup.loopback`
        // to `.proxy` without manual override, and `SetupStepPage(step: .loopback)` must show working
        // status while hiding the stale `.failed` built-in tunnel alert.
        let tunnelModel = makeModel()
        defer { tunnelModel.loopback.pause(); tunnelModel.stopSession() }
        XCTAssertTrue(tunnelModel.tunnel.available, "full test app embeds PokiTunnel")
        tunnelModel.setup.loopback = .builtIn
        do { try await tunnelModel.tunnel.connect() } catch { }
        guard case .failed = tunnelModel.tunnel.state else {
            return XCTFail("expected simulator tunnel.connect() to enter .failed, got \(tunnelModel.tunnel.state)")
        }
        tunnelModel.loopback.simulate(.working(ms: 1591))
        XCTAssertEqual(tunnelModel.setup.loopback, .proxy,
                       "working external loopback must migrate stale .builtIn choice to .proxy when built-in tunnel is not connected")
        XCTAssertNil(tunnelModel.problem)

        let loopbackStepLabels = try await renderedLabels(
            of: NavigationStack { SetupStepPage(step: .loopback) },
            model: tunnelModel,
            waitFor: { $0.contains { $0.contains("本地连接已开启") } }
        )
        let loopbackStepJoined = loopbackStepLabels.joined(separator: " | ")
        XCTAssertTrue(loopbackStepLabels.contains { $0.contains("本地连接已开启") },
                      "Loopback step must show working status: \(loopbackStepJoined)")
        XCTAssertFalse(loopbackStepJoined.contains("模拟器不支持") || loopbackStepJoined.contains("The local VPN needs"),
                       "Loopback step must hide stale built-in tunnel error while external loopback works: \(loopbackStepJoined)")

        // Even if `.builtIn` is still present while external loopback is already working, opening
        // `SetupStepPage(step: .loopback)` must NOT auto-dial the built-in tunnel,
        // and `startSession` must migrate `.builtIn` to `.proxy` when `!tunnel.connected && !tunnel.busy`.
        let guardStepModel = makeModel()
        defer { guardStepModel.loopback.pause(); guardStepModel.stopSession() }
        XCTAssertTrue(guardStepModel.tunnel.available)
        XCTAssertEqual(guardStepModel.tunnel.state, .off)
        guardStepModel.loopback.simulate(.working(ms: 1591))
        guardStepModel.setup.loopback = .builtIn

        _ = try await renderedLabels(
            of: NavigationStack { SetupStepPage(step: .loopback) },
            model: guardStepModel,
            waitFor: { $0.contains { $0.contains("本地连接已开启") } }
        )
        await Task.yield()
        XCTAssertEqual(guardStepModel.tunnel.state, .off,
                       "SetupStepPage(.loopback) must not auto-connect built-in tunnel while external loopback is working")

        let startSessionModel = makeModel()
        defer { startSessionModel.loopback.pause(); startSessionModel.stopSession() }
        XCTAssertTrue(startSessionModel.tunnel.available)
        XCTAssertEqual(startSessionModel.tunnel.state, .off)
        startSessionModel.loopback.simulate(.working(ms: 1591))
        startSessionModel.setup.loopback = .builtIn
        startSessionModel.startSession(reconnectLocal: false)
        XCTAssertEqual(startSessionModel.setup.loopback, .proxy,
                       "startSession must migrate .builtIn to .proxy when external loopback works and built-in tunnel is not connected")
        XCTAssertTrue(startSessionModel.sessionOn)
        XCTAssertNil(startSessionModel.problem)
        XCTAssertEqual(startSessionModel.tunnel.state, .off)

        // Stale loopback problem set while loopback was down clears once local_ddi makes canStartTasks true.
        let ddiModel = makeModel(imageMounted: { true })
        defer { ddiModel.stopSession() }
        ddiModel.setup.loopback = .none
        ddiModel.loopback.simulate(.noAnswer)
        ddiModel.startSession()
        XCTAssertNotNil(ddiModel.problem)

        ddiModel.runnerChanged(RunnerStatus(state: "running", code: "local_ddi"))
        XCTAssertTrue(ddiModel.canStartTasks)
        XCTAssertNil(ddiModel.problem, "canStartTasks via local_ddi must clear stale loopback problem")
        XCTAssertFalse(Issue.current(ddiModel).contains { $0.id == "problem" || $0.id == "loopback" })
    }

    /// 5. Pairing-refusal reasons (via `Issue.localizedProblem` and `Issue.current(model)` /
    /// `PokiDetailsView`) must render cleanly in Chinese with ZERO raw English reason leaks.
    func testAllPairingReasonsNeverLeakRawEnglishInChinese() async throws {
        AppLocalization.shared.preference = "zh-Hans"

        // Pairing refusal via `Issue.localizedProblem` must translate known reasons and drop unknown English.
        let refusedCert = Issue.localizedProblem("The phone refused the pairing (invalid cert). Pair again in Setup.")
        XCTAssertTrue(refusedCert.contains("重新配对") && refusedCert.contains("配对证书已失效或不受信任"), refusedCert)
        XCTAssertFalse(refusedCert.contains("invalid cert") || refusedCert.contains("The phone refused"), refusedCert)

        let refusedUnknown = Issue.localizedProblem("The phone refused the pairing (x509 verify mismatch). Pair again in Setup.")
        XCTAssertTrue(refusedUnknown.contains("重新配对"), refusedUnknown)
        XCTAssertFalse(refusedUnknown.contains("x509") || refusedUnknown.contains("mismatch") || refusedUnknown.contains("The phone refused"), refusedUnknown)

        // Pairing trouble surfaced through `Issue.current(model)` and `PokiDetailsView` must also hide raw English.
        ModelKeys.setCustomURL("http://127.0.0.1:9/v1", in: storage.storage)
        ModelKeys.setCustomModel("fake-model", in: storage.storage)
        ModelKeys.setSelectedProvider(.custom, in: storage.storage)
        let model = makeModel()
        defer { model.stopSession() }
        model.setup.loopback = .proxy
        model.loopback.simulate(.working(ms: 12))
        model.startSession()
        model.wakeRunner()
        model.runnerChanged(RunnerStatus(state: "failed", detail: "invalid cert from peer", code: "pairing"))

        let pairingIssue = try XCTUnwrap(Issue.current(model).first { $0.id == "pairing" })
        XCTAssertEqual(pairingIssue.title, "重新配对此 iPhone")
        XCTAssertTrue(pairingIssue.text.contains("配对证书已失效或不受信任"), pairingIssue.text)
        XCTAssertFalse(pairingIssue.text.contains("invalid cert"), "raw English leaked in pairing issue: \(pairingIssue.text)")

        let detailsLabels = try await renderedLabels(
            of: PokiDetailsView(openSetup: {}, path: .constant(NavigationPath())),
            model: model,
            waitFor: { $0.contains { $0.contains("重新配对此 iPhone") } }
        )
        let detailsJoined = detailsLabels.joined(separator: " | ")
        XCTAssertTrue(detailsJoined.contains("配对证书已失效或不受信任"), "PokiDetailsView must localize pairing reason: \(detailsJoined)")
        XCTAssertFalse(detailsJoined.contains("invalid cert"), "PokiDetailsView leaked raw English pairing reason: \(detailsJoined)")

        // Unrecognized English pairing detail must also be summarized cleanly in Chinese without leaking raw text.
        model.runnerChanged(RunnerStatus(state: "failed", detail: "x509 verify mismatch", code: "pairing"))
        let unknownPairingIssue = try XCTUnwrap(Issue.current(model).first { $0.id == "pairing" })
        XCTAssertTrue(unknownPairingIssue.text.contains("重新配对"), unknownPairingIssue.text)
        XCTAssertFalse(unknownPairingIssue.text.contains("x509") || unknownPairingIssue.text.contains("mismatch"),
                       "unrecognized English pairing reason leaked: \(unknownPairingIssue.text)")

        AppLocalization.shared.preference = "zh-Hant"
        let refusedCertHant = Issue.localizedProblem("The phone refused the pairing (invalid cert). Pair again in Setup.")
        XCTAssertTrue(refusedCertHant.contains("重新配對") && refusedCertHant.contains("配對憑證已失效或不受信任"), refusedCertHant)
        XCTAssertFalse(refusedCertHant.contains("invalid cert"), refusedCertHant)
    }

    /// 6. Explicit isolated `PokiStorage` instances never inherit or mutate a pre-configured outer
    /// storage's credentials (including the same OpenAI Keychain item and legacy Codex entries),
    /// pairing file, language preferences, or originally absent keys.
    func testIsolatedStoragePreservesPreconfiguredHostCredentialsAndPreferences() throws {
        let outer = storage.storage

        // Seed outer storage like a pre-configured host: OpenAI key, selected provider,
        // localization, pairing.plist, and a legacy Codex Keychain entry.
        try ModelKeys.save("test-host-openai-credential", for: .openai, storage: outer)
        ModelKeys.setSelectedProvider(.openai, in: outer)
        let outerLocalization = AppLocalization(storage: outer)
        outerLocalization.preference = "zh-Hans"
        let hostPairingData = Data("host-pairing-record".utf8)
        try hostPairingData.write(to: outer.pairingFileURL)
        let outerLegacyCodexAccount = "cli|aaaaaaaaaaaaaaaa"
        try storage.seedCodexCredential(
            accessToken: "outer-legacy-codex-token",
            refreshToken: "outer-legacy-refresh",
            account: outerLegacyCodexAccount,
            accessible: kSecAttrAccessibleWhenUnlocked
        )

        // Preconditions on outer storage: existing values present and untouched keys absent.
        XCTAssertTrue(ModelKeys.hasUsableKey(in: outer))
        XCTAssertNil(outer.defaults.object(forKey: ApprovalClassifier.modeKey))
        XCTAssertNil(ModelKeys.key(.anthropic, storage: outer))
        XCTAssertNil(ModelKeys.key(.chatgpt, storage: outer))

        let inner = try IsolatedTestStorage(prefix: "health-inner")
        do {
            defer { try? inner.tearDown() }
            let innerStorage = inner.storage

            // S2: directly read the SAME OpenAI credential item and evaluate hasUsableKey with .openai selected.
            XCTAssertNil(ModelKeys.key(.openai, storage: innerStorage), "inner storage must not read outer OpenAI credential")
            ModelKeys.setSelectedProvider(.openai, in: innerStorage)
            XCTAssertFalse(ModelKeys.hasUsableKey(in: innerStorage), "inner storage with .openai selected must still have no usable key")

            // S2: Codex legacy fixture isolation boundary — outer legacy cli|* item must never migrate into inner storage.
            XCTAssertEqual(CodexAccount.prepareStorage(storage: innerStorage), .empty)
            XCTAssertNil(CodexAccount.readAccessToken(storage: innerStorage))
            let innerLegacyAccount = "cli|bbbbbbbbbbbbbbbb"
            try inner.seedCodexCredential(
                accessToken: "inner-legacy-codex-token",
                refreshToken: "inner-legacy-refresh",
                account: innerLegacyAccount,
                accessible: kSecAttrAccessibleWhenUnlocked
            )
            XCTAssertEqual(CodexAccount.prepareStorage(storage: innerStorage), .migrated)
            XCTAssertEqual(CodexAccount.readAccessToken(storage: innerStorage), "inner-legacy-codex-token")
            XCTAssertNil(try Keychain.read(innerLegacyAccount, service: innerStorage.codexService))

            // P1: SetupState/AppModel pairing.plist isolation — building AppModel must not read or mirror outer/host pairing.plist.
            let model = makeModel(storage: innerStorage)
            defer { model.stopSession() }
            XCTAssertNil(model.pairingPath, "isolated AppModel must not see outer or host pairing.plist")
            XCTAssertNil(try Keychain.read("setup.pairing", storage: innerStorage), "isolated AppModel must not mirror outer or host pairing.plist into Keychain")
            model.setup.loopback = .proxy
            model.loopback.simulate(.working(ms: 12))
            model.startSession()

            // P1: Mutate localization and keys that are absent in outer storage inside inner storage.
            let innerLocalization = AppLocalization(storage: innerStorage)
            innerLocalization.preference = "zh-Hant"
            model.approvalMode = .off
            try ModelKeys.save("inner-only-anthropic-key", for: .anthropic, storage: innerStorage)
            XCTAssertEqual(innerStorage.defaults.string(forKey: AppLocalization.key), "zh-Hant")
            XCTAssertEqual(innerStorage.appGroupDefaults.string(forKey: AppLocalization.effectiveKey), "zh-Hant")
        }

        // Verify outer storage's existing values remained completely intact.
        XCTAssertEqual(ModelKeys.key(.openai, storage: outer), "test-host-openai-credential")
        XCTAssertEqual(ModelKeys.selectedProvider(in: outer), .openai)
        XCTAssertTrue(ModelKeys.hasUsableKey(in: outer))
        XCTAssertEqual(outer.defaults.string(forKey: AppLocalization.key), "zh-Hans")
        XCTAssertEqual(outer.appGroupDefaults.string(forKey: AppLocalization.effectiveKey), "zh-Hans")
        XCTAssertEqual(try Data(contentsOf: outer.pairingFileURL), hostPairingData)
        XCTAssertNotNil(try Keychain.read(outerLegacyCodexAccount, service: outer.codexService), "outer legacy Codex entry must remain untouched by inner migration")
        XCTAssertEqual(CodexAccount.prepareStorage(storage: outer), .migrated)
        XCTAssertEqual(CodexAccount.readAccessToken(storage: outer), "outer-legacy-codex-token")

        // Verify outer storage's originally absent keys remained absent.
        XCTAssertNil(outer.defaults.object(forKey: ApprovalClassifier.modeKey))
        XCTAssertNil(ModelKeys.key(.anthropic, storage: outer))
        XCTAssertNil(ModelKeys.key(.chatgpt, storage: outer))

        // Verify real host `.live` localization keys remained untouched (both existing values and missing-key absence).
        hostLocalization.assertUnchanged()
    }

    /// 7. P1 / ST-1 regression: isolated `PokiStorage` instances follow their own approval mode,
    /// sensitivity, model selection, voice account settings, and subscription bridge boundary
    /// regardless of outer or `.live` storage configuration, and never write or mutate `.live`
    /// or outer storage.
    func testIsolatedApprovalAndSubscriptionBoundariesIgnoreOuterAndLiveStorage() async throws {
        // Capture read-only snapshots of real `.live` UserDefaults keys without mutating `.live`.
        let liveKeys = [
            ApprovalClassifier.modeKey,
            ApprovalClassifier.levelKey,
            "chat.provider",
            "chat.model",
            "models.enabled.voice",
            "voice.model",
            "voice.openai.enabled",
            "wantsOn",
        ]
        var liveSnapshot: [String: Any?] = [:]
        for key in liveKeys {
            liveSnapshot[key] = UserDefaults.standard.object(forKey: key)
        }

        // Configure outer isolated storage with `.off` (Never Ask), `.permissive`, and an OpenAI key.
        let outer = storage.storage
        outer.defaults.set(ApprovalClassifier.Mode.off.rawValue, forKey: ApprovalClassifier.modeKey)
        outer.defaults.set(ApprovalClassifier.Level.permissive.rawValue, forKey: ApprovalClassifier.levelKey)
        try ModelKeys.save("outer-openai-key", for: .openai, storage: outer)
        ModelKeys.setSelectedProvider(.openai, in: outer)

        let inner = try IsolatedTestStorage(prefix: "approval-subscription-inner")
        defer { try? inner.tearDown() }
        let innerStorage = inner.storage

        // 1. ApprovalClassifier route, hasModel, and decide use explicit `storage` rather than `.live` or outer.
        innerStorage.defaults.set(ApprovalClassifier.Mode.confirm.rawValue, forKey: ApprovalClassifier.modeKey)
        innerStorage.defaults.set(ApprovalClassifier.Level.everything.rawValue, forKey: ApprovalClassifier.levelKey)

        let optionalApprovalInner = PendingApproval(
            id: "inner-optional-\(UUID().uuidString)",
            app: "Messages",
            summary: "Tap “Send”",
            reason: #"sending a message ("send")"#,
            expires: Date().addingTimeInterval(60)
        )
        let optionalApprovalOuter = PendingApproval(
            id: "outer-optional-\(UUID().uuidString)",
            app: "Messages",
            summary: "Tap “Send”",
            reason: #"sending a message ("send")"#,
            expires: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(ApprovalClassifier.route(optionalApprovalOuter, voiceOn: false, storage: outer), .allow)
        XCTAssertEqual(ApprovalClassifier.route(optionalApprovalInner, voiceOn: false, storage: innerStorage), .owner)
        XCTAssertTrue(ApprovalClassifier.hasModel(in: outer))
        XCTAssertFalse(ApprovalClassifier.hasModel(in: innerStorage), "isolated storage without a key must not fall back to outer or .live model")

        let noModelVerdict = await ApprovalClassifier.decide(
            optionalApprovalInner,
            level: ApprovalClassifier.Level.saved(in: innerStorage),
            voice: [],
            origin: .chat("inner-test"),
            storage: innerStorage
        )
        XCTAssertFalse(noModelVerdict.allowed)
        XCTAssertEqual(noModelVerdict.reason, "no chat model to ask")

        // 2. End-to-end AppModel + LiveCore optional approval path honors isolated `.confirm` (asks owner).
        InProcessWDA.gate.withLock { $0 = InProcessWDA.OpenGate() }
        let automation = FakeAutomation()
        let transport = SessionScreenTransport(session: automation, screenLabel: { "Call" })
        let innerApp = TestAppFactory.makeApp(
            automation: automation,
            transport: transport,
            storage: innerStorage
        )
        defer {
            automation.answer(nil)
            if innerApp.sessionOn { innerApp.stopSession() }
        }
        XCTAssertEqual(innerApp.approvalMode, .confirm)
        XCTAssertEqual(innerApp.classifierLevel, .everything)
        innerApp.loopback.simulate(.working(ms: 9))
        innerApp.setup.loopback = .proxy
        innerApp.becameActive()
        innerApp.startSession()
        innerApp.wakeRunner()
        for _ in 0..<150 where !["failed", "running"].contains(innerApp.runner.state) {
            try await Task.sleep(for: .milliseconds(20))
        }
        innerApp.runnerChanged(RunnerStatus(state: "running", code: "local_ddi"))
        for _ in 0..<150 where !innerApp.hasOpenInProcessSession {
            try await Task.sleep(for: .milliseconds(20))
        }
        await innerApp.chatTaskBegan()
        let look = await innerApp.runTool("look", arguments: "{}")
        XCTAssertFalse(look.isError, look.text)

        let callTask = Task { await innerApp.runTool("do", arguments: #"{"actions":[{"tap":1}]}"#) }
        for _ in 0..<150 where innerApp.approvals.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pending = try XCTUnwrap(innerApp.approvals.first, "Isolated AppModel with .confirm must ask owner for optional Call approval")
        XCTAssertFalse(ApprovalClassifier.requiresOwner(pending), "Call tap must exercise the optional-approval branch")
        innerApp.resolve(pending, approved: false)
        let deniedResult = await callTask.value
        XCTAssertTrue(deniedResult.isError || deniedResult.text.localizedCaseInsensitiveContains("denied") || deniedResult.text.localizedCaseInsensitiveContains("not allow"), deniedResult.text)

        // 3. With isolated reply settings, typed chat uses the model and voice asks the owner.
        try ModelKeys.saveCustom(address: "http://127.0.0.1:8765/v1", model: "isolated-classifier-model", typedKey: "", storage: innerStorage)
        innerApp.approvalMode = .reply
        innerApp.classifierLevel = .balanced
        XCTAssertTrue(ApprovalClassifier.hasModel(in: innerStorage))
        let replyApproval = PendingApproval(
            id: "inner-reply-\(UUID().uuidString)",
            app: "Messages",
            summary: "Tap “Send”",
            reason: #"sending a message ("send")"#,
            expires: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(ApprovalClassifier.route(replyApproval, voiceOn: false, origin: .chat("inner-chat"), storage: innerStorage), .model(reply: true))
        var voiceApproval = replyApproval
        voiceApproval.id = "inner-voice-\(UUID().uuidString)"
        XCTAssertEqual(ApprovalClassifier.route(voiceApproval, voiceOn: true, origin: .voice("inner-voice"), storage: innerStorage), .owner)

        // 4. Subscription voice boundary: isolated storage without an injected bridge must not silently fall back to `CodexVoice.shared`.
        try inner.seedCodexCredential(accessToken: "inner-isolated-codex-token")
        ModelKeys.setSelectedProvider(.chatgpt, in: innerStorage)
        XCTAssertFalse(innerApp.voice.usesChatGPTSubscription, "Isolated AppModel without an explicit SubscriptionVoice bridge must not report ChatGPT subscription usable via CodexVoice.shared")
        let injectedVoice = TestAppFactory.makeVoice(
            codex: StubSubscriptionVoice(),
            storage: innerStorage
        )
        XCTAssertTrue(injectedVoice.usesChatGPTSubscription, "Isolated VoiceModel with an explicit SubscriptionVoice bridge must match its isolated storage sign-in state")

        // 5. ModelCatalog.setVoice without explicit `account:` resolves `VoiceDirect.settingsAccount(in: storage)`.
        let customProvider = CustomProvider(
            name: "Isolated Voice Gateway",
            endpoints: [CustomEndpoint(url: "https://isolated-voice.invalid/v1")],
            model: "isolated-chat",
            liveVoice: true
        )
        CustomProviders.setAll([customProvider], in: innerStorage)
        XCTAssertEqual(VoiceDirect.settingsAccount(in: innerStorage), .custom(customProvider.id))
        ModelCatalog.setVoice("isolated-rt-model", on: true, storage: innerStorage)
        let customVoiceKey = "models.enabled.voice" + VoiceAccount.custom(customProvider.id).storeSuffix
        XCTAssertTrue(ModelCatalog.voiceOn(for: .custom(customProvider.id), storage: innerStorage).contains("isolated-rt-model"))
        XCTAssertNil(outer.defaults.object(forKey: customVoiceKey))
        XCTAssertNil(UserDefaults.standard.object(forKey: customVoiceKey))

        // 6. Verify outer storage and real `.live` storage remained completely unchanged.
        XCTAssertEqual(ApprovalClassifier.mode(in: outer), .off)
        XCTAssertEqual(ApprovalClassifier.Level.saved(in: outer), .permissive)
        XCTAssertEqual(ModelKeys.key(.openai, storage: outer), "outer-openai-key")
        XCTAssertEqual(ModelKeys.selectedProvider(in: outer), .openai)

        for key in liveKeys {
            let expected = liveSnapshot[key] ?? nil
            let actual = UserDefaults.standard.object(forKey: key)
            XCTAssertEqual(actual != nil, expected != nil, "Live UserDefaults presence changed for \(key)")
            if let expectedString = expected as? String {
                XCTAssertEqual(actual as? String, expectedString, "Live UserDefaults string changed for \(key)")
            } else if let expectedBool = expected as? Bool {
                XCTAssertEqual(actual as? Bool, expectedBool, "Live UserDefaults bool changed for \(key)")
            } else if let expectedArray = expected as? [String] {
                XCTAssertEqual(actual as? [String], expectedArray, "Live UserDefaults array changed for \(key)")
            }
        }
        hostLocalization.assertUnchanged()
    }

    @MainActor
    private struct StubSubscriptionVoice: SubscriptionVoice {
        func prepare(onEvent: @escaping (String, [String: Any]) -> Void, onTool: @escaping (String, String) async -> PhoneAnswer) async throws {}
        func start(offer: String) async throws -> String { "stub-sdp" }
        func stop() {}
    }

    // MARK: - Helpers

    private func renderedLabels<Content: View>(
        of view: Content,
        model: AppModel,
        waitFor condition: @escaping ([String]) -> Bool = { !$0.isEmpty }
    ) async throws -> [String] {
        let chat = ChatModel(app: model)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = TestWindowHost()
        defer { host.hide() }
        let window = try host.show(
            view
                .environment(model)
                .environment(chat)
                .environment(\.locale, AppLocalization.locale),
            frame: CGRect(x: 0, y: 0, width: scene.screen.bounds.width, height: 1800)
        )

        let drawn = expectation(description: "rendered SwiftUI frame")
        let frames = DisplayFrameObserver { drawn.fulfill() }
        let display = CADisplayLink(target: frames, selector: #selector(DisplayFrameObserver.tick))
        display.add(to: .main, forMode: .common)
        await fulfillment(of: [drawn], timeout: 5)
        display.invalidate()

        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                window.layoutIfNeeded()
                return condition(TestAccessibility.labelsAndValues(in: window))
            }
        }, object: nil)
        await fulfillment(of: [ready], timeout: 5)
        return TestAccessibility.labelsAndValues(in: window)
    }
}

private final class DisplayFrameObserver: NSObject {
    private var remaining = 2
    private let onDone: () -> Void
    init(onDone: @escaping () -> Void) { self.onDone = onDone }
    @objc func tick() {
        remaining -= 1
        if remaining == 0 { onDone() }
    }
}
