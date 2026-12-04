import Foundation
import SwiftData
import Testing
@testable import OpenSeason

// MARK: - Mock HTTP

/// Serves canned responses keyed by URL host, so tests can run in parallel.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status: Int
        var body: String
        var headers: [String: String] = [:]
        /// Fails the request with this network error instead of replying.
        var failure: URLError.Code? = nil

        static func fail(_ code: URLError.Code) -> Reply { Reply(status: 0, body: "", failure: code) }
    }

    nonisolated(unsafe) private static var queues: [String: [Reply]] = [:]
    nonisolated(unsafe) private static var captured: [String: [URLRequest]] = [:]
    private static let lock = NSLock()

    static func enqueue(host: String, _ replies: [Reply]) {
        lock.withLock { queues[host, default: []] += replies }
    }

    static func requests(host: String) -> [URLRequest] {
        lock.withLock { captured[host] ?? [] }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        var stored = request
        if stored.httpBody == nil, let stream = request.httpBodyStream {
            stored.httpBody = Data(reading: stream)
        }
        let reply: Reply? = Self.lock.withLock {
            Self.captured[host, default: []].append(stored)
            guard var queue = Self.queues[host], !queue.isEmpty else { return nil }
            let next = queue.removeFirst()
            Self.queues[host] = queue
            return next
        }
        let resolved = reply ?? Reply(status: 500, body: "{\"error\":{\"message\":\"no mock reply\"}}")
        if let failure = resolved.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: resolved.status, httpVersion: nil, headerFields: resolved.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(resolved.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension Data {
    init(reading stream: InputStream) {
        self.init()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            append(buffer, count: count)
        }
    }
}

func uniqueHost() -> String { "mock-\(UUID().uuidString.prefix(8).lowercased()).test" }

func body(of request: URLRequest) throws -> JSONValue {
    try JSONValue.parse(try #require(request.httpBody))
}

let weatherTool = LLMToolDefinition(
    name: "get_weather",
    description: "Weather for a city.",
    parameters: ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]]
)

// MARK: - JSONValue

struct JSONValueTests {
    @Test func roundTripsAndAccesses() throws {
        let value: JSONValue = ["name": "x", "count": 3, "ratio": 0.5, "ok": true, "items": [1, "two", nil]]
        let parsed = try JSONValue.parse(value.jsonString)
        #expect(parsed == value)
        #expect(parsed["count"]?.numberValue == 3)
        #expect(parsed["items"]?[1]?.stringValue == "two")
        #expect(value.jsonString.contains("\"count\":3"), "integers encode without a decimal point")
    }

    @Test func lenientScalars() {
        #expect(JSONValue.string("yes").boolValue == true)
        #expect(JSONValue.string("42.5").numberValue == 42.5)
        #expect(JSONValue.null.stringValue == nil)
    }
}

// MARK: - OpenAI-compatible

struct OpenAICompatibleTests {
    func client(host: String, key: String? = "sk-test", field: String = "max_tokens") -> OpenAICompatibleClient {
        OpenAICompatibleClient(
            baseURL: URL(string: "https://\(host)/v1/")!, modelsURL: nil, model: "test-model", apiKey: key,
            maxTokensField: field, transport: HTTPTransport(session: MockURLProtocol.session(), maxRetries: 2)
        )
    }

    @Test func buildsChatCompletionsBody() throws {
        let call = LLMToolCall(id: "call_1", name: "get_weather", arguments: ["city": "Paris"], rawArguments: "{\"city\":\"Paris\"}")
        let request = LLMRequest(
            system: "Be brief.",
            messages: [
                .user("Weather?"),
                .assistant(LLMAssistantTurn(text: "", toolCalls: [call], providerContent: nil)),
                .toolResults([LLMToolResult(callID: "call_1", name: "get_weather", content: "Sunny", isError: false)]),
            ],
            tools: [weatherTool],
            maxTokens: 500
        )
        let body = client(host: "x.test", field: "max_completion_tokens").body(for: request)
        #expect(body["model"] == "test-model")
        #expect(body["max_completion_tokens"] == 500)
        #expect(body["max_tokens"] == nil)
        #expect(body["messages"]?[0]?["role"] == "system")
        #expect(body["messages"]?[2]?["content"] == "", "empty string, not null (some servers reject null)")
        #expect(body["messages"]?[2]?["tool_calls"]?[0]?["function"]?["arguments"] == "{\"city\":\"Paris\"}")
        #expect(body["messages"]?[3]?["role"] == "tool")
        #expect(body["messages"]?[3]?["tool_call_id"] == "call_1")
        #expect(body["tools"]?[0]?["function"]?["name"] == "get_weather")
        #expect(body["tool_choice"] == "auto")
    }

    @Test func parsesToolCallsAndText() throws {
        let json = """
        {"model":"m-1","choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,
          "reasoning_content":"thinking...",
          "tool_calls":[{"id":"c1","type":"function","function":{"name":"get_weather","arguments":"{\\"city\\":\\"Oslo\\"}"}},
                        {"type":"function","function":{"name":"get_weather","arguments":"{bad json"}}]}}],
         "usage":{"prompt_tokens":12,"completion_tokens":7}}
        """
        let response = try OpenAICompatibleClient.parseResponse(Data(json.utf8), model: "fallback")
        #expect(response.model == "m-1")
        #expect(response.stopReason == .toolUse)
        #expect(response.turn.text == "")
        #expect(response.turn.toolCalls.count == 2)
        #expect(response.turn.toolCalls[0].arguments["city"] == "Oslo")
        #expect(response.turn.toolCalls[1].hasValidArguments == false)
        #expect(response.turn.toolCalls[1].id.hasPrefix("call_1_"), "missing ids are generated")
        #expect(response.usage == LLMUsage(inputTokens: 12, outputTokens: 7))
    }

    @Test func parsesOpenRouterModelMetadata() throws {
        let json = """
        {"data":[
          {"id":"deepseek/deepseek-v4.1-flash","name":"DeepSeek: V4.1 Flash","context_length":1048576,
           "pricing":{"prompt":"0.00000005","completion":"0.00000048"},"supported_parameters":["tools","tool_choice"]},
          {"id":"some/model:free","pricing":{"prompt":"0","completion":"0"},"supported_parameters":["temperature"]},
          {"id":"plain"}]}
        """
        let models = try OpenAICompatibleClient.parseModels(Data(json.utf8))
        #expect(models.map(\.id) == ["deepseek/deepseek-v4.1-flash", "plain", "some/model:free"])
        let deepseek = models[0]
        #expect(deepseek.supportsTools == true)
        #expect(deepseek.isFree == false)
        #expect(deepseek.contextLength == 1_048_576)
        #expect(abs((deepseek.inputPricePerMillion ?? 0) - 0.05) < 1e-9)
        #expect(deepseek.priceLabel == "$0.05 / $0.48 per M")
        #expect(models[2].isFree == true)
        #expect(models[2].supportsTools == false)
        #expect(models[2].priceLabel == "free")
        #expect(models[1].supportsTools == nil && models[1].priceLabel == nil)
    }

    @Test func openRouterCachingAndSessions() {
        let request = LLMRequest(system: "s", messages: [.user("hi")], sessionID: "abc")
        let claude = OpenAICompatibleClient(baseURL: URL(string: "https://openrouter.ai/api/v1")!, modelsURL: nil,
                                            model: "anthropic/claude-sonnet-5.5", apiKey: "k")
        #expect(claude.body(for: request)["cache_control"] == ["type": "ephemeral"])
        #expect(claude.body(for: request)["session_id"] == "abc")

        let deepseek = OpenAICompatibleClient(baseURL: URL(string: "https://openrouter.ai/api/v1")!, modelsURL: nil,
                                              model: "deepseek/deepseek-v4.1-flash", apiKey: "k")
        #expect(deepseek.body(for: request)["cache_control"] == nil, "DeepSeek caches automatically")
        #expect(deepseek.body(for: request)["session_id"] == "abc")

        let other = OpenAICompatibleClient(baseURL: URL(string: "https://bedrock-runtime.us-east-1.amazonaws.com/openai/v1")!,
                                           modelsURL: nil, model: "anthropic/x", apiKey: "k")
        #expect(other.body(for: request)["cache_control"] == nil)
        #expect(other.body(for: request)["session_id"] == nil)
    }

    @Test func parsesCostAndCachedTokens() throws {
        let json = #"{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}],"usage":{"prompt_tokens":1000,"completion_tokens":20,"prompt_tokens_details":{"cached_tokens":800},"cost":0.00123}}"#
        let response = try OpenAICompatibleClient.parseResponse(Data(json.utf8), model: "m")
        #expect(response.usage.cachedInputTokens == 800)
        #expect(response.usage.cost == 0.00123)
        let total = response.usage + LLMUsage(inputTokens: 10, outputTokens: 1)
        #expect(total.inputTokens == 1010)
        #expect(total.cachedInputTokens == 800)
        #expect(total.cost == 0.00123)
        #expect((LLMUsage() + LLMUsage()).cost == nil, "no cost reported stays unknown, not $0")
    }

    @Test func sendsWithBearerAndRetriesRateLimits() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [
            .init(status: 429, body: "{\"error\":{\"message\":\"slow down\"}}", headers: ["retry-after": "0"]),
            .init(status: 200, body: "{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\"OK\"}}]}"),
        ])
        let response = try await client(host: host).send(LLMRequest(system: "", messages: [.user("hi")]))
        #expect(response.turn.text == "OK")
        #expect(response.stopReason == .endTurn)
        let requests = MockURLProtocol.requests(host: host)
        #expect(requests.count == 2)
        #expect(requests[0].url?.path() == "/v1/chat/completions")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    }

    @Test func retriesDroppedConnectionsAndTimeouts() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [
            .fail(.networkConnectionLost),
            .fail(.timedOut),
            .init(status: 200, body: "{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\"OK\"}}]}"),
        ])
        var client = client(host: host)
        client.transport.networkRetryDelays = [0]
        let response = try await client.send(LLMRequest(system: "", messages: [.user("hi")]))
        #expect(response.turn.text == "OK")
        #expect(MockURLProtocol.requests(host: host).count == 3)
    }

    @Test func givesUpOnNetworkErrorsAfterRetries() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.fail(.networkConnectionLost), .fail(.networkConnectionLost), .fail(.networkConnectionLost)])
        var client = client(host: host) // maxRetries: 2
        client.transport.networkRetryDelays = [0]
        await #expect(throws: URLError.self) {
            try await client.send(LLMRequest(system: "", messages: [.user("hi")]))
        }
        #expect(MockURLProtocol.requests(host: host).count == 3)

        let other = uniqueHost()
        MockURLProtocol.enqueue(host: other, [.fail(.badURL)])
        await #expect(throws: URLError.self) {
            try await self.client(host: other).send(LLMRequest(system: "", messages: [.user("hi")]))
        }
        #expect(MockURLProtocol.requests(host: other).count == 1, "not a network hiccup, so no retry")
    }

    @Test func reportsHTTPErrors() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 403, body: "{\"error\":{\"message\":\"Free tier is restricted\"}}")])
        await #expect(throws: LLMError.http(status: 403, message: "Free tier is restricted")) {
            try await client(host: host).send(LLMRequest(system: "", messages: [.user("hi")]))
        }
    }

    @Test func failsFastOnLongRetryAfter() async throws {
        // A used-up quota: 429 with a retry-after of over two hours. Must not look hung.
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(
            status: 429,
            body: #"{"type":"error","error":{"type":"FreeUsageLimitError","message":"Free usage limit reached."}}"#,
            headers: ["retry-after": "8095"]
        )])
        let start = Date.now
        do {
            _ = try await client(host: host).send(LLMRequest(system: "", messages: [.user("hi")]))
            Issue.record("expected an error")
        } catch let LLMError.http(status, message) {
            #expect(status == 429)
            #expect(message.hasPrefix("Free usage limit reached."))
            #expect(message.contains("try again in 2 hours"), "\(message)")
        }
        #expect(Date.now.timeIntervalSince(start) < 2)
        #expect(MockURLProtocol.requests(host: host).count == 1, "no retries")
    }

    @Test func omitsAuthWithoutKey() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 200, body: "{\"data\":[{\"id\":\"gpt-oss:20b\"}]}")])
        let models = try await client(host: host, key: nil).listModels()
        #expect(models.map(\.id) == ["gpt-oss:20b"])
        #expect(MockURLProtocol.requests(host: host).first?.value(forHTTPHeaderField: "Authorization") == nil)
    }
}

// MARK: - Anthropic

struct AnthropicClientTests {
    @Test func buildsMessagesBodyAndReplaysProviderContent() throws {
        let thinking: JSONValue = [
            ["type": "thinking", "thinking": "", "signature": "sig"],
            ["type": "tool_use", "id": "toolu_1", "name": "get_weather", "input": ["city": "Paris"]],
        ]
        let call = LLMToolCall(id: "toolu_1", name: "get_weather", arguments: ["city": "Paris"], rawArguments: "{}")
        let request = LLMRequest(
            system: "Be brief.",
            messages: [
                .user("Weather?"),
                .assistant(LLMAssistantTurn(text: "", toolCalls: [call], providerContent: thinking)),
                .toolResults([LLMToolResult(callID: "toolu_1", name: "get_weather", content: "Sunny", isError: true)]),
            ],
            tools: [weatherTool],
            maxTokens: 1000,
            effort: "high"
        )
        let client = AnthropicClient(baseURL: URL(string: "https://api.anthropic.com")!, model: "claude-opus-5-5", apiKey: "k")
        let body = client.body(for: request)
        #expect(body["system"] == "Be brief.")
        #expect(body["messages"]?[1]?["content"] == thinking, "thinking blocks are sent back unchanged")
        #expect(body["messages"]?[2]?["content"]?[0]?["type"] == "tool_result")
        #expect(body["messages"]?[2]?["content"]?[0]?["is_error"] == true)
        #expect(body["tools"]?[0]?["input_schema"]?["type"] == "object")
        #expect(body["output_config"]?["effort"] == "high")
        #expect(body["fallbacks"] == "default")
        #expect(body["thinking"] == nil, "Opus 5.5 runs adaptive thinking when omitted")

        let urlRequest = try client.urlRequest(for: request)
        #expect(urlRequest.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(urlRequest.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(urlRequest.value(forHTTPHeaderField: "anthropic-beta") == AnthropicClient.fallbackBeta)
        #expect(urlRequest.value(forHTTPHeaderField: "x-api-key") == "k")
    }

    @Test func noFallbackForOtherModels() {
        let client = AnthropicClient(baseURL: URL(string: "https://api.anthropic.com")!, model: "claude-haiku-5-5", apiKey: "k")
        #expect(client.body(for: LLMRequest(system: "", messages: [.user("x")]))["fallbacks"] == nil)
    }

    @Test func parsesContentBlocks() throws {
        let json = """
        {"model":"claude-opus-5-5","stop_reason":"tool_use","usage":{"input_tokens":30,"output_tokens":9},
         "content":[{"type":"thinking","thinking":"","signature":"abc"},{"type":"text","text":"Checking."},
                    {"type":"tool_use","id":"toolu_9","name":"get_weather","input":{"city":"Rome"}}]}
        """
        let response = try AnthropicClient.parseResponse(Data(json.utf8), model: "x")
        #expect(response.stopReason == .toolUse)
        #expect(response.turn.text == "Checking.")
        #expect(response.turn.toolCalls.first?.arguments["city"] == "Rome")
        #expect(response.turn.providerContent?.arrayValue?.count == 3)
        #expect(response.usage.outputTokens == 9)
    }
}

// MARK: - Factory, presets, tester, keychain

struct ProviderSetupTests {
    @Test func factoryValidates() {
        let base = ProviderConfig(name: "OpenRouter", kind: .openAICompatible, baseURL: "https://openrouter.ai/api/v1",
                                  modelsURL: "", model: "m", maxTokensField: "", requiresAPIKey: true, apiKey: nil)
        #expect(throws: LLMError.missingAPIKey("OpenRouter")) { try LLMClientFactory.make(base) }

        var bad = base
        bad.baseURL = "not a url"
        bad.apiKey = "k"
        #expect(throws: LLMError.invalidURL("not a url")) { try LLMClientFactory.make(bad) }

        var local = base
        local.requiresAPIKey = false
        #expect((try? LLMClientFactory.make(local)) is OpenAICompatibleClient)

        var anthropic = base
        anthropic.kind = .anthropic
        anthropic.apiKey = "k"
        #expect((try? LLMClientFactory.make(anthropic)) is AnthropicClient)
    }

    @Test func presetsAreComplete() {
        for preset in ProviderPreset.all where preset.id != "custom" {
            #expect(URL(string: preset.baseURL)?.host() != nil, "\(preset.name)")
        }
        #expect(ProviderPreset.all.first == .openRouter, "OpenRouter is the default")
        #expect(ProviderPreset.openRouter.model == "deepseek/deepseek-v4.1-flash")
        #expect(!ProviderPreset.all.contains { $0.baseURL.contains("opencode.ai") || $0.baseURL.contains("localhost") })
        #expect(ProviderPreset.bedrockErgo.maxTokensField == "max_completion_tokens")
    }

    @Test func urlPathJoining() {
        #expect(URL(string: "https://a.test/v1/")!.appendingAPIPath("models").absoluteString == "https://a.test/v1/models")
        #expect(URL(string: "https://a.test/v1")!.appendingAPIPath("chat/completions").absoluteString == "https://a.test/v1/chat/completions")
    }

    @Test func connectionTesterPassesWithToolCalls() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [
            .init(status: 200, body: #"{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}]}"#),
            .init(status: 200, body: #"{"choices":[{"finish_reason":"tool_calls","message":{"content":"","tool_calls":[{"id":"c1","type":"function","function":{"name":"record_value","arguments":"{\"value\":\"ping\"}"}}]}}]}"#),
            .init(status: 200, body: #"{"choices":[{"finish_reason":"stop","message":{"content":"Done."}}]}"#),
        ])
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://\(host)/v1")!, modelsURL: nil, model: "m",
                                            apiKey: nil, transport: HTTPTransport(session: MockURLProtocol.session()))
        let checks = await ConnectionTester.run(client)
        #expect(checks.map(\.title) == ["Reply", "Tool calling"])
        let allPassed = checks.allSatisfy { $0.passed }
        #expect(allPassed, "\(checks.map(\.detail))")
    }

    @Test func connectionTesterFailsWithoutToolCalls() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [
            .init(status: 200, body: #"{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}]}"#),
            .init(status: 200, body: #"{"choices":[{"finish_reason":"stop","message":{"content":"I can't use tools."}}]}"#),
        ])
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://\(host)/v1")!, modelsURL: nil, model: "m",
                                            apiKey: nil, transport: HTTPTransport(session: MockURLProtocol.session()))
        let checks = await ConnectionTester.run(client)
        #expect(checks.first?.passed == true)
        #expect(checks.last?.passed == false)
        #expect(checks.last?.detail.contains("did not call the tool") == true)
    }

    @Test func keychainRoundTrip() throws {
        let service = "app.openseason.tests.\(UUID().uuidString)"
        defer { Keychain.delete(account: "a", service: service) }
        #expect(Keychain.get(account: "a", service: service) == nil)
        try Keychain.set("secret-1", account: "a", service: service)
        #expect(Keychain.get(account: "a", service: service) == "secret-1")
        try Keychain.set("secret-2", account: "a", service: service)
        #expect(Keychain.get(account: "a", service: service) == "secret-2")
        Keychain.delete(account: "a", service: service)
        #expect(Keychain.get(account: "a", service: service) == nil)
    }
}

@MainActor
struct ProviderProfileStoreTests {
    @Test func seedsOpenRouterOnce() throws {
        let container = try AppStore.makeContainer(inMemory: true)
        let context = container.mainContext
        try DefaultDataSeeder.seedIfNeeded(in: context)
        try DefaultDataSeeder.seedIfNeeded(in: context)
        let profiles = try context.fetch(FetchDescriptor<AIProviderProfile>())
        #expect(profiles.map(\.name) == ["OpenRouter"])
        #expect(profiles.first?.model == "deepseek/deepseek-v4.1-flash")
    }

    @Test func removesLegacyProvidersFromOlderStores() throws {
        let container = try AppStore.makeContainer(inMemory: true)
        let context = container.mainContext
        // A version-4 store: household plus the old OpenCode Zen and Ollama profiles.
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "BCBS FEP Blue Basic")
        household.seedVersion = 4
        context.insert(household)
        let zen = AIProviderProfile(preset: .custom)
        zen.name = "OpenCode Zen"
        zen.baseURL = "https://opencode.ai/inference/openai/v1"
        let ollama = AIProviderProfile(preset: .custom)
        ollama.name = "Ollama (this Mac)"
        ollama.baseURL = "http://localhost:11434/v1"
        let mine = AIProviderProfile(preset: .anthropic)
        [zen, ollama, mine].forEach(context.insert)
        try context.save()

        try DefaultDataSeeder.seedIfNeeded(in: context)
        let names = Set(try context.fetch(FetchDescriptor<AIProviderProfile>()).map(\.name))
        #expect(names == ["Anthropic", "OpenRouter"])
        #expect(household.seedVersion == DefaultDataSeeder.currentVersion)
    }

    @Test func taskAssignmentFallsBack() throws {
        let older = AIProviderProfile(preset: .openRouter, createdAt: .distantPast)
        let newer = AIProviderProfile(preset: .anthropic, createdAt: .now)
        let profiles = [newer, older]
        let defaults = try #require(UserDefaults(suiteName: "openseason-tests-\(UUID().uuidString)"))
        #expect(AITask.lookups.profile(from: profiles, defaults: defaults)?.name == "OpenRouter")
        defaults.set(newer.profileID.uuidString, forKey: AITask.lookups.defaultsKey)
        #expect(AITask.lookups.profile(from: profiles, defaults: defaults)?.name == "Anthropic")
        defaults.set(UUID().uuidString, forKey: AITask.lookups.defaultsKey)
        #expect(AITask.lookups.profile(from: profiles, defaults: defaults)?.name == "OpenRouter", "deleted profile falls back")
    }
}
