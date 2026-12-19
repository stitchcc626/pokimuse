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

    // MARK: Full model list (38 models), caching, enabled merge and routing

    /// Sanitized fixture of the gateway list (no key, no session): all 38 models with their real
    /// types, recommended APIs, limits, image inputs, reasoning efforts and API base URLs.
    private static let fixtureRows: [String] = [
        "deepseek-v4.1-flash|DeepSeek V4.1 Flash 1214|chat|chat-completions|chat-completions|1000000|384000|1|low,high,max",
        "deepseek-v4-pro|DeepSeek V4 Pro|chat|chat-completions|chat-completions|1000000|384000|0|high,max",
        "glm-5.3|GLM-5.3|chat|chat-completions|chat-completions|1000000|131072|0|low,high,max",
        "grok-4.7|Grok 4.7|chat|responses|responses|500000|500000|1|low,medium,high,xhigh",
        "glm-5.3-flash|GLM-5.3-Flash|chat|chat-completions|chat-completions|1000000|131072|1|low,high,max",
        "gpt-5.6-luna|GPT-5.6 Luna|chat|responses|responses|1050000|128000|1|none,low,medium,high,xhigh,max",
        "gpt-6-luna|GPT-6 Luna|chat|responses|responses|1050000|128000|1|none,low,medium,high,xhigh,max",
        "claude-haiku-5-5|Claude Haiku 5.5|chat|messages|messages|1000000|128000|1|low,medium,high,xhigh,max",
        "kimi-k3|Kimi K3|chat|chat-completions|chat-completions|1048576|1048576|1|max",
        "mimo-v2.6-flash|MiMo-V2.6-Flash|chat|chat-completions|chat-completions|1048576|131072|1|",
        "mimo-v2.6-pro|MiMo-V2.6-Pro|chat|chat-completions|chat-completions|1048576|131072|1|",
        "minimax-m3|MiniMax-M3|chat|messages|messages|1000000|131072|1|",
        "minimax-m3.1-flash|MiniMax M3.1 Flash|chat|chat-completions|chat-completions|1000000|524288|1|low,medium,high,xhigh,max",
        "qwen3.8-max|Qwen3.8 Max|chat|messages|messages|1000000|131072|1|low,medium,xhigh",
        "qwen3.8-flash|Qwen3.8 Flash|chat|messages|messages|1000000|131072|1|low,medium,xhigh",
        "qwen3.7-plus|Qwen3.7 Plus|chat|messages|messages|1000000|65536|1|",
        "kimi-k3.1-pro|Kimi K3.1 Pro|chat|chat-completions|chat-completions|1048576|1048576|1|low,high,max",
        "iceman-contributor-free|Iceman Contributor Free|chat|chat-completions|chat-completions|1048576|131072|0|",
        "gemini-4-argon|Gemini 4 Argon|chat|interactions|generate-content,interactions|1048576|65536|1|low,medium,high",
        "hy4|Hy4|chat|chat-completions|chat-completions|1048576|65536|1|none,high",
        "qwen4-max|Qwen4 Max|chat|messages|messages|1000000|262144|1|low,high,xhigh",
        "longcat-2.5|LongCat-2.5|chat|chat-completions|chat-completions|1000000|262144|1|",
        "step-5|Step 5|chat|chat-completions|chat-completions|1000000|65536|1|low,medium,high,xhigh,max",
        "hy4-flash|Hy4 flash|chat|chat-completions|chat-completions|1048576|65536|1|none,high",
        "beam-contributor|Beam Contributor|chat|chat-completions|chat-completions|1048576|131072|0|low,medium,high,xhigh,max",
        "glm-5.4|GLM-5.4|chat|chat-completions|chat-completions|1000000|131072|1|low,high,max",
        "minimax-m4|MiniMax M4|chat|chat-completions|chat-completions,messages|1000000|262144|1|low,medium,high,xhigh,max",
        "subq-savant-1.4-free|SubQ Savant 1.4 Free|chat|responses|responses|4194304|4194304|1|low,high,max",
        "muse-ember-1.1|Muse Ember 1.1|chat|responses|responses|1048576|270000|1|minimal,low,medium,high,xhigh,max",
        "deepseek-v4.1-flash-fast|DeepSeek V4.1 Flash 1214 Fast|chat|chat-completions|chat-completions|1000000|384000|1|low,high,max",
        "jev-1.14|Jev 1.14|decision|systemone|systemone|64000||1|",
        "gemini-decision-1|Gemini Decision 1|decision|systemone|systemone|262144||1|",
        "gpt-6-luna-decision|GPT-6 Luna Decision|decision|systemone|systemone|1050000|128000|1|",
        "text-embedding-3-small|text-embedding-3-small|embedding|embeddings|embeddings|8192|0|0|",
        "qwen3-embedding-8b|Qwen3 Embedding 8B|embedding|embeddings|embeddings|32768|0|0|",
        "gemini-embedding-2|Gemini Embedding 2|embedding|embeddings|embeddings|8192|3072|0|",
        "gemini-decision-2|Gemini Decision 2|decision|systemone|systemone|262144||1|",
        "jev-1.16|Jev 1.16|decision|systemone|systemone|64000||1|",
    ]

    private static func baseURL(forAPI name: String) -> String {
        switch name {
        case "messages": "https://opencode.ai/inference/go/anthropic/v1"
        case "generate-content", "interactions": "https://opencode.ai/inference/go/google/v1beta"
        case "systemone": "https://opencode.ai/inference/go/systemone/v1"
        default: "https://opencode.ai/inference/go/openai/v1"
        }
    }

    private static func fixtureData() throws -> Data {
        var items: [[String: Any]] = []
        for row in fixtureRows {
            let parts = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            XCTAssertEqual(parts.count, 9, "bad fixture row: \(row)")
            let id = parts[0], name = parts[1], type = parts[2], recommended = parts[3]
            var api: [String: Any] = [:]
            for apiName in parts[4].split(separator: ",").map(String.init) {
                api[apiName] = ["base_url": baseURL(forAPI: apiName), "sdk": ["aisdk": "fixture"]]
            }
            let outputs: [String] = type == "decision" ? ["decision"] : (type == "embedding" ? ["embedding"] : ["text"])
            let inputs: [String] = parts[7] == "1" ? ["text", "image/png"] : ["text"]
            var limit: [String: Any] = ["context": Int(parts[5]) ?? 0]
            if !parts[6].isEmpty { limit["output"] = Int(parts[6]) ?? 0 }
            var reasoning: [String: Any] = ["supported": type == "chat"]
            let efforts = parts[8].isEmpty ? [] : parts[8].split(separator: ",").map(String.init)
            if !efforts.isEmpty { reasoning["effort"] = efforts }
            let item: [String: Any] = [
                "id": id,
                "object": "model",
                "owned_by": "opencode",
                "name": name,
                "canonical_id": "fixture/\(id)",
                "type": type,
                "modalities": ["input": inputs, "output": outputs],
                "capabilities": ["tools": ["supported": type == "chat"], "reasoning": reasoning],
                "limit": limit,
                "api": api,
                "recommended_api": recommended,
            ]
            items.append(item)
        }
        return try JSONSerialization.data(withJSONObject: ["object": "list", "data": items])
    }

    private func cacheFixture(in storage: PokiStorage, providerID: UUID) throws {
        storage.defaults.set(try Self.fixtureData(), forKey: "opencodeGo.models.\(providerID.uuidString)")
    }

    func testFixtureParsesAll38ModelsAndPreservesMetadata() throws {
        let list = try XCTUnwrap(OpenCodeGoModels.parse(try Self.fixtureData()))
        XCTAssertEqual(list.count, 38)
        XCTAssertEqual(list.filter { $0.type == "chat" }.count, 30)
        XCTAssertEqual(list.filter { $0.type == "decision" }.count, 5)
        XCTAssertEqual(list.filter { $0.type == "embedding" }.count, 3)

        let deepseek = try XCTUnwrap(list.first { $0.id == "deepseek-v4.1-flash" })
        XCTAssertEqual(deepseek.type, "chat")
        XCTAssertEqual(deepseek.recommendedAPI, "chat-completions")
        XCTAssertEqual(deepseek.apiBaseURLs["chat-completions"], "https://opencode.ai/inference/go/openai/v1")
        XCTAssertEqual(deepseek.inputModalities, ["text", "image/png"])
        XCTAssertEqual(deepseek.outputModalities, ["text"])
        XCTAssertTrue(deepseek.supportsImage)
        XCTAssertTrue(deepseek.reasoning)
        XCTAssertEqual(deepseek.efforts, ["low", "high", "max"])
        XCTAssertEqual(deepseek.contextWindow, 1_000_000)
        XCTAssertEqual(deepseek.maxTokens, 384_000)

        let luna = try XCTUnwrap(list.first { $0.id == "gpt-6-luna" })
        XCTAssertEqual(luna.recommendedAPI, "responses")
        XCTAssertEqual(luna.contextWindow, 1_050_000)
        XCTAssertEqual(luna.maxTokens, 128_000)
        XCTAssertEqual(luna.efforts, ["none", "low", "medium", "high", "xhigh", "max"])

        let haiku = try XCTUnwrap(list.first { $0.id == "claude-haiku-5-5" })
        XCTAssertEqual(haiku.recommendedAPI, "messages")
        XCTAssertEqual(haiku.apiBaseURLs["messages"], "https://opencode.ai/inference/go/anthropic/v1")

        let gemini = try XCTUnwrap(list.first { $0.id == "gemini-4-argon" })
        XCTAssertEqual(gemini.recommendedAPI, "interactions")
        XCTAssertEqual(gemini.apiBaseURLs["generate-content"], "https://opencode.ai/inference/go/google/v1beta")
        XCTAssertEqual(gemini.apiBaseURLs["interactions"], "https://opencode.ai/inference/go/google/v1beta")
        XCTAssertEqual(gemini.contextWindow, 1_048_576)
        XCTAssertEqual(gemini.maxTokens, 65_536)

        let jev = try XCTUnwrap(list.first { $0.id == "jev-1.14" })
        XCTAssertEqual(jev.type, "decision")
        XCTAssertEqual(jev.recommendedAPI, "systemone")
        XCTAssertEqual(jev.apiBaseURLs["systemone"], "https://opencode.ai/inference/go/systemone/v1")
        XCTAssertEqual(jev.contextWindow, 64_000)
        XCTAssertNil(jev.maxTokens)
        XCTAssertFalse(jev.reasoning)
        let lunaDecision = try XCTUnwrap(list.first { $0.id == "gpt-6-luna-decision" })
        XCTAssertEqual(lunaDecision.contextWindow, 1_050_000)
        XCTAssertEqual(lunaDecision.maxTokens, 128_000)

        let embedding = try XCTUnwrap(list.first { $0.id == "text-embedding-3-small" })
        XCTAssertEqual(embedding.type, "embedding")
        XCTAssertEqual(embedding.recommendedAPI, "embeddings")
        XCTAssertEqual(embedding.apiBaseURLs["embeddings"], "https://opencode.ai/inference/go/openai/v1")
        XCTAssertEqual(embedding.contextWindow, 8192)
        XCTAssertEqual(embedding.maxTokens, 0)
        XCTAssertEqual(list.first { $0.id == "gemini-embedding-2" }?.maxTokens, 3072)
        XCTAssertEqual(list.first { $0.id == "qwen3-embedding-8b" }?.contextWindow, 32_768)
    }

    func testParseHandlesNSNumberIntAndUnusualAPIStructures() throws {
        let json = #"""
        {"object":"list","data":[
          {"id":"int-limits","type":"chat","recommended_api":"chat-completions","modalities":{"input":["text"],"output":["text"]},"capabilities":{"reasoning":{"supported":true,"effort":["low"]}},"api":{"chat-completions":{"base_url":"https://opencode.ai/inference/go/openai/v1"},"broken":"not-an-api","nullish":null},"limit":{"context":123456,"output":65432}},
          {"id":"double-limits","type":"chat","limit":{"context":123456.0,"output":65432.0}},
          {"id":"string-limits","type":"CHAT","limit":{"context":"65536","output":"4096"}},
          {"id":"empty-limit","type":"chat","limit":{},"capabilities":{"reasoning":true}},
          {"id":"missing-limit","type":"chat","api":{}},
          {"id":"","type":"chat"},
          {"id":"same-id","type":"chat"},
          {"id":"same-id","type":"chat"}
        ]}
        """#
        let list = try XCTUnwrap(OpenCodeGoModels.parse(Data(json.utf8)))
        XCTAssertEqual(list.map(\.id), ["int-limits", "double-limits", "string-limits", "empty-limit", "missing-limit", "same-id"])
        let intLimits = try XCTUnwrap(list.first { $0.id == "int-limits" })
        XCTAssertEqual(intLimits.contextWindow, 123_456)
        XCTAssertEqual(intLimits.maxTokens, 65_432)
        XCTAssertEqual(intLimits.apiBaseURLs, ["chat-completions": "https://opencode.ai/inference/go/openai/v1"])
        XCTAssertEqual(list.first { $0.id == "double-limits" }?.contextWindow, 123_456)
        XCTAssertEqual(list.first { $0.id == "double-limits" }?.maxTokens, 65_432)
        let stringLimits = try XCTUnwrap(list.first { $0.id == "string-limits" })
        XCTAssertEqual(stringLimits.type, "chat")
        XCTAssertEqual(stringLimits.contextWindow, 65_536)
        XCTAssertEqual(stringLimits.maxTokens, 4_096)
        XCTAssertEqual(stringLimits.recommendedAPI, nil)
        XCTAssertNil(list.first { $0.id == "empty-limit" }?.contextWindow)
        XCTAssertNil(list.first { $0.id == "empty-limit" }?.maxTokens)
        XCTAssertEqual(list.first { $0.id == "empty-limit" }?.reasoning, true)
        XCTAssertNil(list.first { $0.id == "missing-limit" }?.contextWindow)
        XCTAssertEqual(list.first { $0.id == "missing-limit" }?.apiBaseURLs, [:])
        XCTAssertEqual(list.first { $0.id == "missing-limit" }?.inputModalities, ["text"])

        // A bare array is tolerated as well, and an empty list is still rejected.
        let bare = try XCTUnwrap(OpenCodeGoModels.parse(Data("[{\"id\":\"bare\",\"type\":\"chat\"}]".utf8)))
        XCTAssertEqual(bare.map(\.id), ["bare"])
        XCTAssertNil(OpenCodeGoModels.parse(Data("not json".utf8)))
        XCTAssertNil(OpenCodeGoModels.parse(Data("{\"data\":[]}".utf8)))
    }

    func testCachedAndBundledListsExposeAllTypesAndInfo() throws {
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let providerID = UUID()
        try cacheFixture(in: storage, providerID: providerID)

        XCTAssertEqual(OpenCodeGoModels.allModels(providerID: providerID, storage: storage).count, 38)
        XCTAssertEqual(OpenCodeGoModels.chatModels(providerID: providerID, storage: storage).count, 30)
        let decisions = OpenCodeGoModels.decisionModels(providerID: providerID, storage: storage)
        XCTAssertEqual(Set(decisions.map(\.id)), ["jev-1.14", "jev-1.16", "gemini-decision-1", "gemini-decision-2", "gpt-6-luna-decision"])
        let embeddings = OpenCodeGoModels.embeddingModels(providerID: providerID, storage: storage)
        XCTAssertEqual(Set(embeddings.map(\.id)), ["text-embedding-3-small", "qwen3-embedding-8b", "gemini-embedding-2"])

        // info() answers for every type from the cache.
        XCTAssertEqual(OpenCodeGoModels.info("gpt-6-luna", providerID: providerID, storage: storage)?.type, "chat")
        let decision = try XCTUnwrap(OpenCodeGoModels.info("jev-1.14", providerID: providerID, storage: storage))
        XCTAssertEqual(decision.type, "decision")
        XCTAssertEqual(decision.contextWindow, 64_000)
        let embedding = try XCTUnwrap(OpenCodeGoModels.info("gemini-embedding-2", providerID: providerID, storage: storage))
        XCTAssertEqual(embedding.type, "embedding")
        XCTAssertEqual(embedding.maxTokens, 3072)
        XCTAssertFalse(OpenCodeGoModels.isChatModel("jev-1.14", providerID: providerID, storage: storage))
        XCTAssertFalse(OpenCodeGoModels.isChatModel("text-embedding-3-small", providerID: providerID, storage: storage))
        XCTAssertTrue(OpenCodeGoModels.isChatModel("gpt-6-luna", providerID: providerID, storage: storage))
        XCTAssertTrue(OpenCodeGoModels.isChatModel("a-model-the-owner-typed", providerID: providerID, storage: storage))

        // Without a cached list the bundled 38 models answer too.
        let freshID = UUID()
        XCTAssertEqual(OpenCodeGoModels.allModels(providerID: freshID, storage: storage).count, 38)
        XCTAssertEqual(OpenCodeGoModels.chatModels(providerID: freshID, storage: storage).count, 30)
        XCTAssertEqual(OpenCodeGoModels.decisionModels(providerID: freshID, storage: storage).count, 5)
        XCTAssertEqual(OpenCodeGoModels.embeddingModels(providerID: freshID, storage: storage).count, 3)
        XCTAssertEqual(OpenCodeGoModels.info("jev-1.14", providerID: freshID, storage: storage)?.type, "decision")
        XCTAssertEqual(OpenCodeGoModels.info("text-embedding-3-small", providerID: freshID, storage: storage)?.contextWindow, 8192)
    }

    func testEveryChatModelRoutesByRecommendedAPIAndUsesListedLimits() throws {
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let provider = OpenCodeGo.provider()
        CustomProviders.upsert(provider, storage: storage)
        try cacheFixture(in: storage, providerID: provider.id)
        let chat = OpenCodeGoModels.chatModels(providerID: provider.id, storage: storage)
        XCTAssertEqual(chat.count, 30)

        var counts: [String: Int] = [:]
        for model in chat {
            let route = try XCTUnwrap(OpenCodeGoRouting.route(for: model), "no route for \(model.id)")
            let recommended = model.recommendedAPI ?? ""
            counts[recommended, default: 0] += 1
            switch recommended {
            case "chat-completions":
                XCTAssertEqual(route.api, .openAICompletions, model.id)
                XCTAssertEqual(route.baseURL, "https://opencode.ai/inference/go/openai/v1", model.id)
            case "responses":
                XCTAssertEqual(route.api, .openAIResponses, model.id)
                XCTAssertEqual(route.baseURL, "https://opencode.ai/inference/go/openai/v1", model.id)
            case "messages":
                XCTAssertEqual(route.api, .anthropicMessages, model.id)
                XCTAssertEqual(route.baseURL, "https://opencode.ai/inference/go/anthropic", model.id)
            case "interactions", "generate-content":
                // Gemini models are translated by Go on Chat Completions.
                XCTAssertEqual(route.api, .openAICompletions, model.id)
                XCTAssertEqual(route.baseURL, "https://opencode.ai/inference/go/openai/v1", model.id)
            default:
                XCTFail("unexpected recommended_api \(recommended) for \(model.id)")
            }
        }
        XCTAssertEqual(counts["chat-completions"], 18)
        XCTAssertEqual(counts["responses"], 5)
        XCTAssertEqual(counts["messages"], 6)
        XCTAssertEqual(counts["interactions"], 1)

        // piModel takes contextWindow from limit.context and maxTokens from limit.output for all 30.
        for model in chat {
            let pi = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: model.id, provider: provider, storage: storage), model.id)
            XCTAssertEqual(pi.contextWindow, model.contextWindow, model.id)
            XCTAssertEqual(pi.maxTokens, model.maxTokens, model.id)
            XCTAssertEqual(pi.provider, provider.piProvider, model.id)
        }
        let deepseek = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "deepseek-v4.1-flash", provider: provider, storage: storage))
        XCTAssertEqual(deepseek.api, .openAICompletions)
        XCTAssertEqual(deepseek.contextWindow, 1_000_000)
        XCTAssertEqual(deepseek.maxTokens, 384_000)
        let luna = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "gpt-6-luna", provider: provider, storage: storage))
        XCTAssertEqual(luna.api, .openAIResponses)
        XCTAssertEqual(luna.contextWindow, 1_050_000)
        XCTAssertEqual(luna.maxTokens, 128_000)
        let haiku = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "claude-haiku-5-5", provider: provider, storage: storage))
        XCTAssertEqual(haiku.api, .anthropicMessages)
        XCTAssertEqual(haiku.baseUrl, "https://opencode.ai/inference/go/anthropic")
        XCTAssertEqual(haiku.contextWindow, 1_000_000)
        let gemini = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "gemini-4-argon", provider: provider, storage: storage))
        XCTAssertEqual(gemini.api, .openAICompletions)
        XCTAssertEqual(gemini.contextWindow, 1_048_576)
        XCTAssertEqual(gemini.maxTokens, 65_536)
        let subq = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "subq-savant-1.4-free", provider: provider, storage: storage))
        XCTAssertEqual(subq.contextWindow, 4_194_304)
        XCTAssertEqual(subq.maxTokens, 4_194_304)
        let grok = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "grok-4.7", provider: provider, storage: storage))
        XCTAssertEqual(grok.api, .openAIResponses)
        XCTAssertEqual(grok.contextWindow, 500_000)

        let choice = CustomProviders.choiceID(provider.id, "claude-haiku-5-5")
        let viaChoice = try XCTUnwrap(OpenCodeGoRouting.piModel(forChoice: choice, storage: storage))
        XCTAssertEqual(viaChoice.api, .anthropicMessages)
        XCTAssertEqual(viaChoice.contextWindow, 1_000_000)
    }

    func testPiModelFallsBackWhenLimitsAreMissing() throws {
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let provider = OpenCodeGo.provider()
        let list = [OpenCodeGoModelInfo(id: "mystery-chat", name: "Mystery", type: "chat", recommendedAPI: "chat-completions",
                                        apiBaseURLs: ["chat-completions": "https://opencode.ai/inference/go/openai/v1"],
                                        supportsImage: false, reasoning: false, efforts: [], contextWindow: nil, maxTokens: nil)]
        storage.defaults.set(try JSONEncoder().encode(list), forKey: "opencodeGo.models.\(provider.id.uuidString)")
        let model = try XCTUnwrap(OpenCodeGoRouting.piModel(modelID: "mystery-chat", provider: provider, storage: storage))
        XCTAssertEqual(model.contextWindow, 128_000)
        XCTAssertEqual(model.maxTokens, 32_768)
    }

    // MARK: Refresh

    /// Serves a canned model list (and status) to the injected session, recording each request.
    private final class ModelListStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var status = 200
        nonisolated(unsafe) static var payload = Data()
        nonisolated(unsafe) static var requests: [URLRequest] = []
        static let lock = NSLock()

        static func configure(payload: Data, status: Int = 200) {
            lock.withLock {
                ModelListStub.payload = payload
                ModelListStub.status = status
                ModelListStub.requests = []
            }
        }

        static func makeSession() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ModelListStub.self]
            return URLSession(configuration: configuration)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let request = self.request
            let (status, payload) = Self.lock.withLock { () -> (Int, Data) in
                Self.requests.append(request)
                return (Self.status, Self.payload)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !payload.isEmpty { client?.urlProtocol(self, didLoad: payload) }
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @MainActor
    func testRefreshCachesAll38AndTicksAll30ChatModelsKeepingExistingTicks() async throws {
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let provider = OpenCodeGo.provider()
        CustomProviders.upsert(provider, storage: storage)
        let keptOther = CustomProviders.choiceID(UUID(), "other-provider-model")
        let keptTick = CustomProviders.choiceID(provider.id, "gpt-6-luna")
        storage.defaults.set([keptOther, keptTick], forKey: "models.enabled.custom")

        let payload = try Self.fixtureData()
        ModelListStub.configure(payload: payload, status: 200)
        let session = ModelListStub.makeSession()
        let count = try await OpenCodeGoModels.refresh(providerID: provider.id, storage: storage, session: session)

        XCTAssertEqual(count, 30)
        let requests = ModelListStub.lock.withLock { ModelListStub.requests }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.url, OpenCodeGo.modelsURL)
        // No key is saved in this isolated storage, and the endpoint needs none.
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))

        XCTAssertEqual(OpenCodeGoModels.allModels(providerID: provider.id, storage: storage).count, 38)
        XCTAssertEqual(OpenCodeGoModels.cached(provider.id, storage: storage).count, 38)
        let listed = ModelCatalog.listedCustom(provider.id, storage: storage)
        XCTAssertEqual(listed.count, 30)
        XCTAssertEqual(Set(listed), Set(OpenCodeGoModels.chatModels(providerID: provider.id, storage: storage).map(\.id)))

        let enabled = ModelCatalog.enabled(.custom, storage: storage)
        XCTAssertTrue(enabled.contains(keptOther))
        XCTAssertTrue(enabled.contains(keptTick))
        for id in listed {
            XCTAssertTrue(enabled.contains(CustomProviders.choiceID(provider.id, id)), "\(id) was not ticked")
        }
        let stored = storage.defaults.stringArray(forKey: "models.enabled.custom") ?? []
        XCTAssertTrue(stored.contains(keptOther))
        XCTAssertTrue(stored.contains(keptTick))
        XCTAssertEqual(Set(stored), enabled)
        XCTAssertEqual(enabled.count, 31)
        XCTAssertFalse(OpenCodeGoModels.isStale(providerID: provider.id, storage: storage))
    }

    @MainActor
    func testRefreshIfNeededLoadsMissingList() async throws {
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let provider = OpenCodeGo.provider()
        CustomProviders.upsert(provider, storage: storage)
        XCTAssertTrue(OpenCodeGoModels.isStale(providerID: provider.id, storage: storage))
        let payload = try Self.fixtureData()
        ModelListStub.configure(payload: payload, status: 200)
        await OpenCodeGoModels.refreshIfNeeded(providerID: provider.id, storage: storage, session: ModelListStub.makeSession())

        XCTAssertEqual(OpenCodeGoModels.cached(provider.id, storage: storage).count, 38)
        XCTAssertEqual(ModelCatalog.listedCustom(provider.id, storage: storage).count, 30)
        let enabled = ModelCatalog.enabled(.custom, storage: storage)
        for id in ModelCatalog.listedCustom(provider.id, storage: storage) {
            XCTAssertTrue(enabled.contains(CustomProviders.choiceID(provider.id, id)))
        }
        // A fresh list is not stale, so a second call makes no request.
        let before = ModelListStub.lock.withLock { ModelListStub.requests.count }
        await OpenCodeGoModels.refreshIfNeeded(providerID: provider.id, storage: storage, session: ModelListStub.makeSession())
        let after = ModelListStub.lock.withLock { ModelListStub.requests.count }
        XCTAssertEqual(before, 1)
        XCTAssertEqual(after, 1)
    }

    @MainActor
    func testFailedRefreshKeepsPreviousCacheListedAndTicks() async throws {
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        let provider = OpenCodeGo.provider()
        CustomProviders.upsert(provider, storage: storage)
        let payload = try Self.fixtureData()
        ModelListStub.configure(payload: payload, status: 200)
        let session = ModelListStub.makeSession()
        _ = try await OpenCodeGoModels.refresh(providerID: provider.id, storage: storage, session: session)
        let cachedBefore = OpenCodeGoModels.cached(provider.id, storage: storage)
        let listedBefore = ModelCatalog.listedCustom(provider.id, storage: storage)
        let enabledBefore = ModelCatalog.enabled(.custom, storage: storage)

        ModelListStub.configure(payload: Data("{\"error\":{\"message\":\"boom\"}}".utf8), status: 500)
        do {
            _ = try await OpenCodeGoModels.refresh(providerID: provider.id, storage: storage, session: session)
            XCTFail("A 500 must throw")
        } catch let failure as OpenCodeGo.Failure {
            XCTAssertEqual(failure, .server(500))
        }
        ModelListStub.configure(payload: Data("not json".utf8), status: 200)
        do {
            _ = try await OpenCodeGoModels.refresh(providerID: provider.id, storage: storage, session: session)
            XCTFail("A malformed body must throw")
        } catch let failure as OpenCodeGo.Failure {
            XCTAssertEqual(failure, .badPayload)
        }

        XCTAssertEqual(OpenCodeGoModels.cached(provider.id, storage: storage), cachedBefore)
        XCTAssertEqual(OpenCodeGoModels.cached(provider.id, storage: storage).count, 38)
        XCTAssertEqual(ModelCatalog.listedCustom(provider.id, storage: storage), listedBefore)
        XCTAssertEqual(ModelCatalog.enabled(.custom, storage: storage), enabledBefore)
    }
}
