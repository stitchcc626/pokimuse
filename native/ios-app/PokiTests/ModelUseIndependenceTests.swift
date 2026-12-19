import Foundation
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

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// Decision model failures fall back to the Chat model, and the next decision starts with the
/// picked decision model again.
@MainActor
final class DecisionFallbackTests: XCTestCase {
    private let question = DecisionQuestion(id: "q", instructions: "Pick one", kind: .choice([("a", "A"), ("b", "B")]))

    private func confidentPrimary() -> StubDecider {
        StubDecider(name: "primary") { _, _ in ["q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05])] }
    }

    func testConfidentPrimaryDoesNotCallChat() async throws {
        let chatCalled = CallCounter()
        let chat = StubDecider(name: "chat") { _, _ in
            chatCalled.increment()
            return ["q": DecisionAnswer(choice: "b", confidence: 0.9)]
        }
        let decider = AuxiliaryDecider(primary: confidentPrimary(), chat: chat, primaryContextWindow: 100_000)
        let result = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "a")
        XCTAssertEqual(chatCalled.value, 0)
    }

    func testPrimaryFailureFallsBackThenNextDecisionReturnsToPrimary() async throws {
        let primaryCalls = CallCounter()
        let chatCalls = CallCounter()
        let primary = StubDecider(name: "primary") { _, _ in
            primaryCalls.increment()
            if primaryCalls.value == 1 { throw DeciderError("primary failed") }
            return ["q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05])]
        }
        let chat = StubDecider(name: "chat") { _, _ in
            chatCalls.increment()
            return ["q": DecisionAnswer(choice: "b", confidence: 0.9)]
        }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)

        let first = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(first["q"]?.choice, "b")
        XCTAssertEqual(primaryCalls.value, 1)
        XCTAssertEqual(chatCalls.value, 1)

        let second = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(second["q"]?.choice, "a")
        XCTAssertEqual(primaryCalls.value, 2)
        XCTAssertEqual(chatCalls.value, 1, "the next decision must return to the primary")
    }

    func testPrimaryFailureNeedsEveryQuestionFromChat() async throws {
        let second = DecisionQuestion(id: "q2", instructions: "Pick one", kind: .choice([("a", "A"), ("b", "B")]))
        let primary = StubDecider(name: "primary") { _, _ in throw DeciderError("primary failed") }
        let chat = StubDecider(name: "chat") { _, _ in ["q": DecisionAnswer(choice: "b", confidence: 0.9)] }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)
        do {
            _ = try await decider.decide(state: .string("state"), questions: [question, second], timeout: 5)
            XCTFail("a missing chat answer should throw")
        } catch {
            XCTAssertTrue(error is DeciderError)
        }
    }

    func testWeakMarginAndMissingAnswersAreReplacedPerQuestion() async throws {
        let second = DecisionQuestion(id: "margin", instructions: "Pick one", kind: .choice([("a", "A"), ("b", "B")]))
        let third = DecisionQuestion(id: "missing", instructions: "Pick one", kind: .choice([("a", "A"), ("b", "B")]))
        let primary = StubDecider(name: "primary") { _, _ in [
            "q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05]),
            "margin": DecisionAnswer(choice: "a", confidence: 0.9, probabilities: ["a": 0.50, "b": 0.45]),
        ] }
        let chat = StubDecider(name: "chat") { _, _ in [
            "q": DecisionAnswer(choice: "b", confidence: 0.99),
            "margin": DecisionAnswer(choice: "b", confidence: 0.8),
            "missing": DecisionAnswer(choice: "b", confidence: 0.85),
        ] }
        let decider = AuxiliaryDecider(primary: primary, chat: chat, primaryContextWindow: 100_000)
        let result = try await decider.decide(state: .string("state"), questions: [question, second, third], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "a", "a confident, clear primary answer stays")
        XCTAssertEqual(result["margin"]?.choice, "b", "a low-margin primary answer is replaced")
        XCTAssertEqual(result["missing"]?.choice, "b", "a missing primary answer comes from chat")
    }

    func testSameModelDecisionAndChatIsStillWrapped() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        try ModelKeys.save("sk-test-fixture", for: .openai, storage: storage)
        ModelKeys.choose(.openai, model: "gpt-6.1-terra", in: storage)
        QuickFixes.pickAccount(.openai, model: "gpt-6.1-terra", in: storage)

        let decider = QuickFixes.makeDecider(in: storage)
        XCTAssertNotNil(decider as? AuxiliaryDecider, "a same-model chat assistant should still wrap the decision model")
    }

    func testPickedDecisionModelThatCannotBuildFallsBackToChatOnly() throws {
        let fixture = try IsolatedTestStorage()
        defer { XCTAssertNoThrow(try fixture.tearDown()) }
        let storage = fixture.storage
        try ModelKeys.save("sk-test-fixture", for: .openai, storage: storage)
        ModelKeys.choose(.openai, model: "gpt-6.1-terra", in: storage)
        let retired = CustomProviders.upsert(
            CustomProvider(name: "Retired", endpoints: [CustomEndpoint(url: "https://example.test/v1")], model: "example-model"),
            storage: storage)
        QuickFixes.pickAccount(.custom, model: CustomProviders.choiceID(retired.id, "example-model"), in: storage)

        let decider = QuickFixes.makeDecider(in: storage)
        XCTAssertNotNil(decider as? ChatOnlyDecider, "chat should answer alone when the picked decision model cannot be built")
        XCTAssertEqual(decider?.name, "Chat model")
    }

    func testCombinedWrapsSameIdentityChatAndConfidentPrimarySkipsIt() async throws {
        let chatCalled = CallCounter()
        let primary = StubDecider(name: "same") { _, _ in ["q": DecisionAnswer(choice: "a", confidence: 0.95, probabilities: ["a": 0.95, "b": 0.05])] }
        let chat = StubDecider(name: "same") { _, _ in
            chatCalled.increment()
            return ["q": DecisionAnswer(choice: "b", confidence: 0.9)]
        }
        let decision = AccountDecisions.ChatDecision(decider: chat, identity: "openai|same")
        let decider = try XCTUnwrap(QuickFixes.combined(primary: primary, primaryContextWindow: 100_000, chat: decision) as? AuxiliaryDecider)
        let result = try await decider.decide(state: .string("state"), questions: [question], timeout: 5)
        XCTAssertEqual(result["q"]?.choice, "a")
        XCTAssertEqual(chatCalled.value, 0)
    }
}
