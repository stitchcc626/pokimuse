import Foundation
import PokiCore
import XCTest
@testable import Poki

/// ChatModel-level regression tests for quick-open: a verified quick launch answers locally once,
/// while a launch that cannot be verified hands the same turn to the model without a local "Done.".
@MainActor
final class QuickRequestChatFallbackTests: XCTestCase {
    private static let modelKeys = ["chat.provider", "chat.customURL", "chat.customModel", "custom.providers",
                                    "chat.customProvider", "chat.model.custom"]
    private var saved: [String: Any?] = [:]
    private var savedInstant: Any?
    private var app: AppModel?
    private var sessions: [String] = []

    override func setUp() async throws {
        for key in Self.modelKeys { saved[key] = UserDefaults.standard.object(forKey: key) }
        savedInstant = UserDefaults.standard.object(forKey: SpeedOptions.instantKey)
        UserDefaults.standard.set(true, forKey: SpeedOptions.instantKey)
        await SessionStore.shared.waitUntilLoaded()
    }

    override func tearDown() async throws {
        for key in Self.modelKeys { UserDefaults.standard.set(saved[key] ?? nil, forKey: key) }
        if let savedInstant { UserDefaults.standard.set(savedInstant, forKey: SpeedOptions.instantKey) }
        else { UserDefaults.standard.removeObject(forKey: SpeedOptions.instantKey) }
        for id in sessions { SessionStore.shared.delete(id) }
        sessions = []
        ChatModel.afterTask = nil
        app = nil
    }

    private func makeChat(on server: FakeCompletions, transport: HTTPTransport, automation: FakeAutomation) -> ChatModel {
        ModelKeys.customURL = "http://127.0.0.1:\(server.port)/v1"
        ModelKeys.customModel = "fake-model"
        ModelKeys.selectedProvider = .custom
        let app = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: automation, transport: transport)
        app.inProcessReadyForProbe()
        self.app = app
        let chat = ChatModel(app: app, kind: .poki, requester: nil, store: nil)
        chat.newConversation()
        sessions.append(chat.sessionID)
        return chat
    }

    private func sendAndWait(_ chat: ChatModel, _ text: String) async throws {
        chat.send(text)
        let deadline = ContinuousClock.now + .seconds(20)
        while chat.running, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(chat.running, "Quick request did not finish")
    }

    private func replies(in chat: ChatModel) -> [String] {
        chat.entries.compactMap { entry in
            if case .poki(let text) = entry.kind { return text }
            return nil
        }
    }

    private static func request(_ request: [String: Any], includesUserText text: String) -> Bool {
        let messages = request["messages"] as? [[String: Any]] ?? []
        return messages.contains { message in
            guard message["role"] as? String == "user" else { return false }
            let content = (message["content"] as? String)
                ?? ((message["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "")
            return content.contains(text)
        }
    }

    func testQuickOpenVerificationFailureHandsOffToModelInSameTurn() async throws {
        let automation = FakeAutomation()
        _ = automation.prepare()
        // Settings stays in front after the launch, so the quick-open verification fails.
        let transport = SessionScreenTransport(session: automation)
        let server = try FakeCompletions(replies: [FakeCompletions.text("The model opened Calculator.")])
        let chat = makeChat(on: server, transport: transport, automation: automation)
        let logStart = AppLog.shared.lines.count
        try await sendAndWait(chat, "open Calculator")

        XCTAssertFalse(server.requests.isEmpty, "The model is called in the same turn after quick-open verification fails")
        XCTAssertTrue(server.requests.contains { Self.request($0, includesUserText: "open Calculator") },
                      "The model request carries the owner's quick-open request")
        let said = replies(in: chat)
        XCTAssertEqual(said.filter { $0 == "The model opened Calculator." }.count, 1, said.joined(separator: " | "))
        XCTAssertFalse(said.contains(AppLocalization.text(LocalizedStringResource("Done."))),
                       "A failed quick open adds no local Done reply: \(said)")
        let addedLogs = Array(AppLog.shared.lines.dropFirst(logStart))
        XCTAssertTrue(addedLogs.contains { $0.contains("quick open could not verify com.apple.calculator; handing off to the model") },
                      addedLogs.joined(separator: "\n"))
    }

    func testQuickOpenSuccessAddsOneDoneAndSkipsModel() async throws {
        let automation = FakeAutomation()
        _ = automation.prepare()
        let transport = SessionScreenTransport(session: automation,
                                               activeApp: { ("com.apple.calculator", "Calculator") })
        let server = try FakeCompletions(replies: [FakeCompletions.text("The model should not be called.")])
        let chat = makeChat(on: server, transport: transport, automation: automation)
        let logStart = AppLog.shared.lines.count
        try await sendAndWait(chat, "open Calculator")

        let done = AppLocalization.text(LocalizedStringResource("Done."))
        let said = replies(in: chat)
        XCTAssertEqual(said.filter { $0 == done }.count, 1, said.joined(separator: " | "))
        XCTAssertTrue(server.requests.isEmpty, "A verified quick open answers locally without calling the model")
        let addedLogs = Array(AppLog.shared.lines.dropFirst(logStart))
        XCTAssertFalse(addedLogs.contains { $0.contains("quick open could not verify") },
                       addedLogs.joined(separator: "\n"))
    }
}
