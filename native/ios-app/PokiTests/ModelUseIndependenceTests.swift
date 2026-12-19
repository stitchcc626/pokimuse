import XCTest
import PokiCore
@testable import Poki

/// Model use picks stay independent: changing Chat, Voice, Decisions or Senses never rewrites
/// another use, and every pick survives a fresh read of the same storage.
@MainActor
final class ModelUseIndependenceTests: XCTestCase {
    private func goProvider(_ fixture: IsolatedTestStorage, name: String = "OpenCode Go Test") throws -> CustomProvider {
        var provider = CustomProvider(name: name,
            endpoints: [CustomEndpoint(url: "https://opencode.ai/inference/go/openai/v1", api: .chatCompletions, found: .chatCompletions)],
            model: "deepseek-v4.1-flash")
        provider.added = ["hy4-flash", "gpt-6-luna", "jev-1.14"]
        let saved = CustomProviders.upsert(provider, storage: fixture.storage)
        try CustomProviders.saveKey("oc_sk_test_fixture", for: saved.id, storage: fixture.storage)
        return saved
    }

    func testEachUseKeepsItsOwnSelection() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let go = try goProvider(fixture)
        let storage = fixture.storage
        let chatID = CustomProviders.choiceID(go.id, "deepseek-v4.1-flash")
        let decisionID = CustomProviders.choiceID(go.id, "jev-1.14")

        ModelPicks.pick(.account(.custom, chatID), for: .chat, storage: storage)
        ModelPicks.pick(.go(go.id, "hy4-flash"), for: .voice, storage: storage)
        ModelPicks.pick(.account(.custom, decisionID), for: .decision, storage: storage)
        ModelPicks.pick(.go(go.id, "gpt-6-luna"), for: .senses, storage: storage)

        XCTAssertEqual(ModelPicks.current(.chat, storage: storage), .account(.custom, chatID))
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "hy4-flash"))
        XCTAssertEqual(ModelPicks.current(.decision, storage: storage), .account(.custom, decisionID))
        XCTAssertEqual(ModelPicks.current(.senses, storage: storage), .go(go.id, "gpt-6-luna"))

        // Changing one use never moves another: switch Chat and assert Voice, Decisions and Senses stay put.
        let otherChat = CustomProviders.choiceID(go.id, "glm-5.3")
        ModelPicks.pick(.account(.custom, otherChat), for: .chat, storage: storage)
        XCTAssertEqual(ModelPicks.current(.voice, storage: storage), .go(go.id, "hy4-flash"))
        XCTAssertEqual(ModelPicks.current(.decision, storage: storage), .account(.custom, decisionID))
        XCTAssertEqual(ModelPicks.current(.senses, storage: storage), .go(go.id, "gpt-6-luna"))

        // A fresh PokiStorage over the same defaults reads all four persisted picks back.
        let reloaded = fixture.storage
        XCTAssertEqual(ModelPicks.current(.chat, storage: reloaded), .account(.custom, otherChat))
        XCTAssertEqual(ModelPicks.current(.voice, storage: reloaded), .go(go.id, "hy4-flash"))
        XCTAssertEqual(ModelPicks.current(.decision, storage: reloaded), .account(.custom, decisionID))
        XCTAssertEqual(ModelPicks.current(.senses, storage: reloaded), .go(go.id, "gpt-6-luna"))
    }
}

/// Scripted deciders for AuxiliaryDecider.
private final class StubDecider: Decider, @unchecked Sendable {
    let name: String
    let patience: Double?
    let body: @Sendable (JSON, [DecisionQuestion]) async throws -> [String: DecisionAnswer]
    init(name: String, patience: Double? = nil, body: @escaping @Sendable (JSON, [DecisionQuestion]) async throws -> [String: DecisionAnswer]) {
        self.name = name
        self.patience = patience
        self.body = body
    }
    func decide(state: JSON, questions: [DecisionQuestion], timeout: Double) async throws -> [String: DecisionAnswer] {
        try await body(state, questions)
    }
}

@MainActor
final class AuxiliaryDeciderTests: XCTestCase {
    private let question = DecisionQuestion(id: "q", instructions: "Pick one", kind: .choice([("a", "A"), ("b", "B")]))
    private var answer: [String: DecisionAnswer] { ["q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05])] }

    func testConfidentPrimaryDoesNotCallChat() async throws {
        let primary = StubDecider(name: "primary") { _, _ in ["q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05])] }
        let chat = StubDecider(name: "chat") { _, _ in XCTFail("chat should not be called"); return self.answer }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)
        let result = try await decider.decide(state: .string("small state"), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "a")
    }

    func testPrimaryFailureFallsBackToChat() async throws {
        let primary = StubDecider(name: "primary") { _, _ in throw DeciderError("primary failed") }
        let chat = StubDecider(name: "chat") { _, _ in ["q": DecisionAnswer(choice: "b", confidence: 0.9, probabilities: ["b": 0.9, "a": 0.1])] }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)
        let result = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "b")
    }

    func testLowConfidenceConsultsChatAndMerges() async throws {
        let primary = StubDecider(name: "primary") { _, _ in ["q": DecisionAnswer(choice: "a", confidence: 0.3, probabilities: ["a": 0.4, "b": 0.3])] }
        let chat = StubDecider(name: "chat") { _, _ in ["q": DecisionAnswer(choice: "b", confidence: 0.9)] }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)
        let result = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "b")
    }

    func testOversizedStateSkipsPrimary() async throws {
        let primary = StubDecider(name: "primary") { _, _ in XCTFail("primary should be skipped for an oversized state"); return ["q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05])] }
        let chat = StubDecider(name: "chat") { _, _ in ["q": DecisionAnswer(choice: "b", confidence: 0.9)] }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 32)
        let result = try await decider.decide(state: .string(String(repeating: "long state ", count: 200)), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "b")
    }

    func testChatFailureKeepsConfidentPrimary() async throws {
        let primary = StubDecider(name: "primary") { _, _ in ["q": DecisionAnswer(choice: "a", confidence: 0.65, probabilities: ["a": 0.65, "b": 0.35])] }
        let chat = StubDecider(name: "chat") { _, _ in throw DeciderError("chat failed") }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)
        let result = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "a")
    }
}