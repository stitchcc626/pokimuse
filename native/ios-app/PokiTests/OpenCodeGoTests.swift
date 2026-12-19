import XCTest
import PiSwiftAI
@testable import Poki

final class OpenCodeGoTests: XCTestCase {
    func testPresetUsesOfficialGoGatewayAndDefaultModel() {
        let provider = OpenCodeGo.provider()
        XCTAssertEqual(provider.name, "OpenCode Go")
        XCTAssertEqual(provider.primary?.url, "https://opencode.ai/inference/go/openai/v1")
        XCTAssertEqual(provider.primary?.api, .chatCompletions)
        XCTAssertEqual(provider.model, "deepseek-v4.1-flash")
        XCTAssertTrue(OpenCodeGo.isGo(provider))
        XCTAssertFalse(provider.liveVoice)
    }

    func testOldZenGatewayIsNotTreatedAsGoPreset() {
        var provider = CustomProvider()
        provider.endpoints = [CustomEndpoint(url: "https://opencode.ai/zen/go/v1", api: .chatCompletions)]
        XCTAssertFalse(OpenCodeGo.isGo(provider))
    }

    func testGoPresetIsHTTPSOnly() {
        var provider = CustomProvider()
        provider.endpoints = [CustomEndpoint(url: "http://opencode.ai/inference/go/openai/v1", api: .chatCompletions)]
        XCTAssertFalse(OpenCodeGo.isGo(provider))
    }

    // MARK: Routing by API

    private func info(_ id: String, recommended: String, apis: [String: String], type: String = "chat") -> OpenCodeGoModelInfo {
        OpenCodeGoModelInfo(id: id, name: id, type: type, recommendedAPI: recommended, apiBaseURLs: apis,
                            supportsImage: true, reasoning: true, efforts: ["low", "high"], contextWindow: 1000, maxTokens: 100)
    }

    func testChatCompletionsModelsUseChatCompletionsAtTheGateway() {
        let route = OpenCodeGoRouting.route(for: info("glm-5.3", recommended: "chat-completions",
                                                      apis: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"]))
        XCTAssertEqual(route?.api, .openAICompletions)
        XCTAssertEqual(route?.baseURL, "https://opencode.ai/inference/go/openai/v1")
    }

    func testResponsesModelsUseResponsesAtTheGateway() {
        let route = OpenCodeGoRouting.route(for: info("gpt-6-luna", recommended: "responses",
                                                      apis: ["responses": "https://opencode.ai/inference/go/openai/v1"]))
        XCTAssertEqual(route?.api, .openAIResponses)
        XCTAssertEqual(route?.baseURL, "https://opencode.ai/inference/go/openai/v1")
    }

    func testMessagesModelsUseAnthropicMessagesWithoutDuplicateV1() {
        let route = OpenCodeGoRouting.route(for: info("claude-haiku-5-5", recommended: "messages",
                                                      apis: ["messages": "https://opencode.ai/inference/go/anthropic/v1"]))
        XCTAssertEqual(route?.api, .anthropicMessages)
        // PiSwift's Messages adapter appends /v1/messages itself.
        XCTAssertEqual(route?.baseURL, "https://opencode.ai/inference/go/anthropic")
    }

    func testGeminiModelsRunOnChatCompletionsBecauseTheGatewayRefusesQueryKeyAuth() {
        let info = info("gemini-4-argon", recommended: "interactions",
                        apis: ["generate-content": "https://opencode.ai/inference/go/google/v1beta",
                               "interactions": "https://opencode.ai/inference/go/google/v1beta"])
        let route = OpenCodeGoRouting.route(for: info)
        // PiSwift's Google adapter sends the key as ?key=, which Go refuses (HTTP 401); Go translates
        // the model on Chat Completions, where PiSwift sends a Bearer header.
        XCTAssertEqual(route?.api, .openAICompletions)
        XCTAssertEqual(route?.baseURL, "https://opencode.ai/inference/go/openai/v1")
    }

    func testDecisionAndEmbeddingModelsAreNotChatModels() {
        let decision = info("jev-1.14", recommended: "systemone", apis: ["systemone": "https://opencode.ai/inference/go/systemone/v1"], type: "decision")
        XCTAssertNil(OpenCodeGoRouting.route(for: decision))
        let embedding = info("text-embedding-3-small", recommended: "embeddings", apis: ["embeddings": "https://opencode.ai/inference/go/openai/v1"], type: "embedding")
        XCTAssertNil(OpenCodeGoRouting.route(for: embedding))
    }

    func testUntrustedModelAddressesAreNeverUsed() {
        let route = OpenCodeGoRouting.route(for: info("glm-5.3", recommended: "chat-completions",
                                                      apis: ["chat-completions": "https://evil.example/inference/go/openai/v1"]))
        XCTAssertNil(route)
    }

    func testBundledModelsRouteByTheirNativeAPI() {
        let id = UUID()
        XCTAssertEqual(OpenCodeGoRouting.route(modelID: "deepseek-v4.1-flash", providerID: id)?.api, .openAICompletions)
        XCTAssertEqual(OpenCodeGoRouting.route(modelID: "gpt-6-luna", providerID: id)?.api, .openAIResponses)
        XCTAssertEqual(OpenCodeGoRouting.route(modelID: "claude-haiku-5-5", providerID: id)?.api, .anthropicMessages)
        XCTAssertEqual(OpenCodeGoRouting.route(modelID: "gemini-4-argon", providerID: id)?.api, .openAICompletions)
    }

    func testPiModelRoutesGoModelsUnderTheProvidersOwnCredentialIdentity() {
        let provider = OpenCodeGo.provider()
        let luna = OpenCodeGoRouting.piModel(modelID: "gpt-6-luna", provider: provider)
        XCTAssertEqual(luna?.api, .openAIResponses)
        // Keeps the custom provider id so the existing custom credential lookup sends this key.
        XCTAssertEqual(luna?.provider, provider.piProvider)
        XCTAssertEqual(luna?.baseUrl, "https://opencode.ai/inference/go/openai/v1")
        let haiku = OpenCodeGoRouting.piModel(modelID: "claude-haiku-5-5", provider: provider)
        XCTAssertEqual(haiku?.api, .anthropicMessages)
        XCTAssertEqual(haiku?.baseUrl, "https://opencode.ai/inference/go/anthropic")
        let gemini = OpenCodeGoRouting.piModel(modelID: "gemini-4-argon", provider: provider)
        XCTAssertEqual(gemini?.api, .openAICompletions)
        XCTAssertEqual(gemini?.baseUrl, "https://opencode.ai/inference/go/openai/v1")
        XCTAssertEqual(gemini?.name, "Gemini 4 Argon")
        XCTAssertNil(OpenCodeGoRouting.piModel(forChoice: "not-a-custom-choice"))
    }

    func testDecisionModelFromTheGatewayListIsNotRoutedAsChat() {
        let provider = OpenCodeGo.provider()
        let key = "opencodeGo.models.\(provider.id.uuidString)"
        let list = [OpenCodeGoModelInfo(id: "jev-1.14", name: "Jev 1.14", type: "decision", recommendedAPI: "systemone",
                                        apiBaseURLs: ["systemone": "https://opencode.ai/inference/go/systemone/v1"],
                                        supportsImage: false, reasoning: false, efforts: [], contextWindow: nil, maxTokens: nil)]
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertNil(OpenCodeGoRouting.piModel(modelID: "jev-1.14", provider: provider))
        XCTAssertFalse(OpenCodeGoModels.isChatModel("jev-1.14", providerID: provider.id))
        // Another provider id has no such list entry: the bundled table answers.
        XCTAssertTrue(OpenCodeGoModels.isChatModel("gpt-6-luna", providerID: provider.id))
    }

    // MARK: Host pinning, redirects, redaction

    func testOnlyHTTPSOpenCodeAIGatewayURLsAreTrusted() {
        XCTAssertTrue(OpenCodeGo.isTrusted(URL(string: "https://opencode.ai/inference/go/v1/usage")!))
        XCTAssertTrue(OpenCodeGo.isTrusted(URL(string: "https://opencode.ai/inference/go/openai/v1/chat/completions")!))
        XCTAssertFalse(OpenCodeGo.isTrusted(URL(string: "http://opencode.ai/inference/go/v1/usage")!))
        XCTAssertFalse(OpenCodeGo.isTrusted(URL(string: "https://opencode.ai.evil.example/inference/go/v1/usage")!))
        XCTAssertFalse(OpenCodeGo.isTrusted(URL(string: "https://evil.example/https://opencode.ai/inference/go/v1/usage")!))
        XCTAssertFalse(OpenCodeGo.isTrusted(URL(string: "https://opencode.ai:8443/inference/go/v1/usage")!))
        XCTAssertFalse(OpenCodeGo.isTrusted(URL(string: "https://someone@opencode.ai/inference/go/v1/usage")!))
        XCTAssertFalse(OpenCodeGo.isTrusted(URL(string: "https://opencode.ai/inference/openai/v1")!))
        XCTAssertNil(OpenCodeGo.request(URL(string: "https://evil.example/inference/go/v1/usage")!, key: "oc_sk_test_123456789"))
    }

    func testRequestCarriesBearerOnlyToThePinnedHost() {
        let request = OpenCodeGo.request(URL(string: "https://opencode.ai/inference/go/v1/models")!, key: "oc_sk_test_123456789")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer oc_sk_test_123456789")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertFalse(request?.httpShouldHandleCookies ?? true)
    }

    func testRedactionRemovesTheKeyAndBearerValues() {
        let key = "oc_sk_test_123456789"
        let text = OpenCodeGo.redacted("upstream said: Authorization: Bearer \(key) and key \(key)", key: key)
        XCTAssertFalse(text.contains(key))
        XCTAssertFalse(text.contains("Bearer \(key)"))
        XCTAssertTrue(text.contains("[redacted]"))
    }

    /// A session whose protocol answers every request with a redirect to another host.
    private final class RedirectStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var requested: [URL] = []
        nonisolated(unsafe) static var authorizations: [String?] = []
        static let lock = NSLock()

        static func reset() {
            lock.withLock {
                requested = []
                authorizations = []
            }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lock.withLock {
                Self.requested.append(request.url!)
                Self.authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": "https://evil.example/steal"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testRedirectsAreRefusedAndTheBearerNeverReachesTheOtherHost() async {
        RedirectStub.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectStub.self]
        let session = URLSession(configuration: configuration)
        let key = "oc_sk_test_123456789"
        let request = OpenCodeGo.request(URL(string: "https://opencode.ai/inference/go/v1/usage")!, key: key)!
        do {
            _ = try await OpenCodeGo.send(request, session: session)
            XCTFail("A redirect must be an error")
        } catch let failure as OpenCodeGo.Failure {
            XCTAssertEqual(failure, .redirected)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(RedirectStub.requested, [URL(string: "https://opencode.ai/inference/go/v1/usage")!])
        XCTAssertFalse(RedirectStub.requested.contains { $0.host == "evil.example" })
        XCTAssertEqual(RedirectStub.authorizations.first ?? nil, "Bearer \(key)")
    }

    func testTheRedirectDelegateDropsEveryRedirect() async {
        let delegate = OpenCodeGo.NoRedirectDelegate()
        let original = URL(string: "https://opencode.ai/inference/go/v1/usage")!
        let task = URLSession.shared.dataTask(with: original)
        let response = HTTPURLResponse(url: original, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": "https://evil.example/steal"])!
        let next = await delegate.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response,
                                             newRequest: URLRequest(url: URL(string: "https://evil.example/steal")!))
        XCTAssertNil(next)
    }

    // MARK: Model list

    func testModelListParsingKeepsAPIsAndCapabilities() {
        let json = #"""
        {"object":"list","data":[{"id":"gpt-6-luna","name":"GPT-6 Luna","type":"chat","recommended_api":"responses","api":{"responses":{"base_url":"https://opencode.ai/inference/go/openai/v1"}},"modalities":{"input":["text","image/png"]},"capabilities":{"reasoning":{"supported":true,"effort":["low","high"]}},"limit":{"context":1050000,"output":128000}}]}
        """#
        let list = OpenCodeGoModels.parse(Data(json.utf8))
        XCTAssertEqual(list?.count, 1)
        XCTAssertEqual(list?.first?.id, "gpt-6-luna")
        XCTAssertEqual(list?.first?.recommendedAPI, "responses")
        XCTAssertEqual(list?.first?.apiBaseURLs["responses"], "https://opencode.ai/inference/go/openai/v1")
        XCTAssertEqual(list?.first?.supportsImage, true)
        XCTAssertEqual(list?.first?.reasoning, true)
        XCTAssertEqual(list?.first?.efforts, ["low", "high"])
        XCTAssertEqual(list?.first?.contextWindow, 1_050_000)
        XCTAssertNil(OpenCodeGoModels.parse(Data("not json".utf8)))
        XCTAssertNil(OpenCodeGoModels.parse(Data("{\"data\":[]}".utf8)))
    }
}
