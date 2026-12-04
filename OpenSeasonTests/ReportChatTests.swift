import Foundation
import Testing
@testable import OpenSeason

struct ReportChatTests {
    let aliases = ["Plan holder (52)": "Dana", "Spouse (49)": "Pat", "Child (17)": "Riley", "Child (11)": "Quinn"]

    @Test func anonymizesNamesTypedInQuestions() {
        let question = "Can pat keep Skyrizi? And Quinn's methylphenidate? We live near Paterson. DANA asks too."
        #expect(ReportChat.anonymize(question, aliases: aliases)
            == "Can Spouse (49) keep Skyrizi? And Child (11)'s methylphenidate? We live near Paterson. Plan holder (52) asks too.")
        #expect(ReportChat.anonymize("No names here", aliases: ["Child (11)": ""]) == "No names here")
    }

    @Test func requestCarriesReportAndConversationWithoutNames() {
        let base = ReportWriterTests().snapshot()
        let input = ReportComposer.writerInput(for: base, lookups: nil, overrides: [])
        let messages = [
            ChatMessage(role: .user, text: ReportChat.anonymize("What does Pat pay for Skyrizi?", aliases: input.aliases)),
            ChatMessage(role: .assistant, text: "Spouse (49) pays $X."),
            ChatMessage(role: .user, text: "And Quinn?"),
        ]
        let request = ReportChat.request(report: input.markdown, messages: messages, sessionID: "chat-1")
        #expect(request.tools.isEmpty)
        #expect(request.sessionID == "chat-1")
        #expect(request.system.contains("<report>\n" + input.markdown))
        #expect(request.system.contains("Do not invent plan-specific facts"))
        guard case .user(let first) = request.messages[0] else { Issue.record("expected a question"); return }
        #expect(first == "What does Spouse (49) pay for Skyrizi?")
        let everything = request.system + first
        for name in ["Dana", "Pat", "Riley"] {
            #expect(everything.range(of: "\\b\(name)\\b", options: .regularExpression) == nil, "\(name) leaked")
        }
    }

    @Test func mergesBackToBackMessages() {
        let merged = ReportChat.merged([
            ChatMessage(role: .user, text: "First?"),
            ChatMessage(role: .user, text: "Second?"),
            ChatMessage(role: .assistant, text: ""),
            ChatMessage(role: .assistant, text: "Answer"),
        ])
        #expect(merged.map(\.role) == [.user, .assistant])
        #expect(merged.first?.text == "First?\n\nSecond?")
    }

    @Test func displayRestoresNamesAndDrawsBullets() {
        let shown = ReportChat.displayText("## Short answer\n- Spouse (49) pays **$1,400**\n  * Child (11): tier 1", aliases: aliases)
        #expect(shown == "**Short answer**\n• Pat pays **$1,400**\n  • Quinn: tier 1")
        #expect(String(ReportChat.attributed("pays **$1,400**").characters) == "pays $1,400")
    }

    @Test func chatIsSavedOnTheReport() throws {
        let report = try ComparisonReport(snapshot: ReportWriterTests().snapshot(), markdown: "")
        #expect(report.chat.isEmpty)
        report.chat = [ChatMessage(role: .user, text: "Hi"), ChatMessage(role: .assistant, text: "Hello", usage: LLMUsage(cost: 0.001))]
        #expect(report.chat.map(\.text) == ["Hi", "Hello"])
        #expect(report.chat.last?.usage?.cost == 0.001)
        report.chat = []
        #expect(report.chatData == nil)
    }
}

struct StreamingTests {
    func collect(_ stream: AsyncThrowingStream<LLMStreamEvent, Error>) async throws -> (pieces: [String], final: LLMResponse?) {
        var pieces: [String] = []
        var final: LLMResponse?
        for try await event in stream {
            switch event {
            case .text(let text): pieces.append(text)
            case .done(let response): final = response
            }
        }
        return (pieces, final)
    }

    @Test func streamsOpenAICompatibleReplies() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 200, body: """
            : OPENROUTER PROCESSING

            data: {"model":"deepseek/deepseek-v4.1-flash","choices":[{"delta":{"role":"assistant","content":"Hel"}}]}

            data: {"choices":[{"delta":{"content":"lo"},"finish_reason":null}]}

            data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

            data: {"choices":[],"usage":{"prompt_tokens":900,"completion_tokens":2,"cost":0.0004,"prompt_tokens_details":{"cached_tokens":800}}}

            data: [DONE]

            """, headers: ["content-type": "text/event-stream"])])
        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://\(host)/api/v1")!, modelsURL: nil, model: "deepseek/deepseek-v4.1-flash",
            apiKey: "sk", transport: HTTPTransport(session: MockURLProtocol.session())
        )
        let (pieces, final) = try await collect(client.stream(LLMRequest(system: "s", messages: [.user("hi")])))
        #expect(pieces == ["Hel", "lo"])
        #expect(final?.turn.text == "Hello")
        #expect(final?.stopReason == .endTurn)
        #expect(final?.usage.cost == 0.0004)
        #expect(final?.usage.cachedInputTokens == 800)

        let body = try JSONValue.parse(try #require(MockURLProtocol.requests(host: host).first?.httpBody))
        #expect(body["stream"] == .bool(true))
        #expect(body["stream_options"]?["include_usage"] == .bool(true))
    }

    @Test func streamErrorsReportTheServerMessage() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 402, body: #"{"error":{"message":"Insufficient credits"}}"#)])
        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://\(host)/api/v1")!, modelsURL: nil, model: "m",
            apiKey: "sk", transport: HTTPTransport(session: MockURLProtocol.session())
        )
        await #expect(throws: LLMError.http(status: 402, message: "Insufficient credits")) {
            _ = try await collect(client.stream(LLMRequest(system: "", messages: [.user("hi")])))
        }
    }

    @Test func streamsAnthropicReplies() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 200, body: """
            event: message_start
            data: {"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":1200,"cache_read_input_tokens":1000}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Stay "}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"put."}}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":3}}

            event: message_stop
            data: {"type":"message_stop"}

            """)])
        let client = AnthropicClient(baseURL: URL(string: "https://\(host)")!, model: "claude-sonnet-5-5", apiKey: "k",
                                     transport: HTTPTransport(session: MockURLProtocol.session()))
        let (pieces, final) = try await collect(client.stream(LLMRequest(system: "s", messages: [.user("hi")])))
        #expect(pieces == ["Stay ", "put."])
        #expect(final?.turn.text == "Stay put.")
        #expect(final?.stopReason == .maxTokens)
        #expect(final?.usage.inputTokens == 1200)
        #expect(final?.usage.outputTokens == 3)
        #expect(final?.usage.cachedInputTokens == 1000)
        let body = try JSONValue.parse(try #require(MockURLProtocol.requests(host: host).first?.httpBody))
        #expect(body["stream"] == .bool(true))
    }

    @Test func clientsWithoutStreamingSendWholeReplies() async throws {
        let (pieces, final) = try await collect(ScriptedClient([.text("All at once")]).stream(LLMRequest(system: "", messages: [])))
        #expect(pieces == ["All at once"])
        #expect(final?.turn.text == "All at once")
    }
}
