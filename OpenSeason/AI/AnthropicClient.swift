import Foundation

/// Anthropic Messages API over raw HTTP (there is no official Swift SDK).
struct AnthropicClient: LLMClient {
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    let baseURL: URL
    let model: String
    let apiKey: String
    var transport = HTTPTransport()
    var timeout: TimeInterval = 600

    /// Models that support server-side refusal fallbacks (`fallbacks: "default"`).
    var usesRefusalFallback: Bool {
        ["claude-opus-5-5", "claude-sonnet-5-5", "claude-opus-5", "claude-fable-5-1", "claude-fable-5-2"].contains(model)
    }

    func send(_ request: LLMRequest) async throws -> LLMResponse {
        let data = try await transport.send(try urlRequest(for: request))
        let response = try Self.parseResponse(data, model: model)
        if response.stopReason == .refusal, response.turn.text.isEmpty, response.turn.toolCalls.isEmpty {
            throw LLMError.refusal
        }
        return response
    }

    /// Streams text replies (`stream: true`). Requests with tools use `send`.
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard request.tools.isEmpty else {
                        continuation.yield(.done(try await send(request)))
                        continuation.finish()
                        return
                    }
                    var urlRequest = try urlRequest(for: request)
                    if case .object(var body) = body(for: request) {
                        body["stream"] = true
                        urlRequest.httpBody = try JSONValue.object(body).jsonData()
                    }
                    let bytes = try await ServerSentEvents.open(urlRequest, session: transport.session)
                    var text = ""
                    var stopReason: LLMStopReason = .endTurn
                    var usage = LLMUsage()
                    var model = self.model
                    for try await event in ServerSentEvents.payloads(bytes) {
                        switch event["type"]?.stringValue {
                        case "message_start":
                            if let name = event["message"]?["model"]?.stringValue { model = name }
                            usage.inputTokens = Int(event["message"]?["usage"]?["input_tokens"]?.numberValue ?? 0)
                            usage.cachedInputTokens = event["message"]?["usage"]?["cache_read_input_tokens"]?.numberValue.map { Int($0) }
                        case "content_block_delta":
                            if event["delta"]?["type"]?.stringValue == "text_delta", let delta = event["delta"]?["text"]?.stringValue {
                                text += delta
                                continuation.yield(.text(delta))
                            }
                        case "message_delta":
                            if let reason = event["delta"]?["stop_reason"]?.stringValue {
                                stopReason = switch reason {
                                case "max_tokens": .maxTokens
                                case "refusal": .refusal
                                case "end_turn", "stop_sequence": .endTurn
                                default: .other(reason)
                                }
                            }
                            if let output = event["usage"]?["output_tokens"]?.numberValue { usage.outputTokens = Int(output) }
                        case "error":
                            throw LLMError.badResponse(event["error"]?["message"]?.stringValue ?? event.jsonString)
                        default:
                            break
                        }
                    }
                    if stopReason == .refusal, text.isEmpty { throw LLMError.refusal }
                    continuation.yield(.done(LLMResponse(
                        turn: LLMAssistantTurn(text: text, toolCalls: [], providerContent: nil),
                        stopReason: stopReason, usage: usage, model: model
                    )))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func listModels() async throws -> [LLMModelInfo] {
        var request = URLRequest(url: baseURL.appendingAPIPath("v1/models?limit=100"), timeoutInterval: 30)
        headers(&request, beta: false)
        let json = try JSONValue.parse(try await transport.send(request))
        return (json["data"]?.arrayValue ?? []).compactMap { entry in
            entry["id"]?.stringValue.map {
                LLMModelInfo(id: $0, name: entry["display_name"]?.stringValue, isFree: false, supportsTools: true)
            }
        }
    }

    // MARK: - Wire format

    func urlRequest(for request: LLMRequest) throws -> URLRequest {
        var urlRequest = URLRequest(url: baseURL.appendingAPIPath("v1/messages"), timeoutInterval: timeout)
        urlRequest.httpMethod = "POST"
        headers(&urlRequest, beta: usesRefusalFallback)
        urlRequest.httpBody = try body(for: request).jsonData()
        return urlRequest
    }

    func body(for request: LLMRequest) -> JSONValue {
        var messages: [JSONValue] = []
        for message in request.messages {
            switch message {
            case .user(let text):
                messages.append(["role": "user", "content": [["type": "text", "text": .string(text)]]])
            case .assistant(let turn):
                // Send the provider's content back unchanged (it may hold thinking blocks).
                let content = turn.providerContent ?? .array(
                    (turn.text.isEmpty ? [] : [["type": "text", "text": .string(turn.text)]])
                        + turn.toolCalls.map { call in
                            ["type": "tool_use", "id": .string(call.id), "name": .string(call.name),
                             "input": call.hasValidArguments ? call.arguments : [:]]
                        }
                )
                messages.append(["role": "assistant", "content": content])
            case .toolResults(let results):
                messages.append([
                    "role": "user",
                    "content": .array(results.map { result in
                        ["type": "tool_result", "tool_use_id": .string(result.callID),
                         "content": .string(result.content), "is_error": .bool(result.isError)]
                    }),
                ])
            }
        }

        var body: [String: JSONValue] = [
            "model": .string(model),
            "max_tokens": .number(Double(request.maxTokens)),
            "messages": .array(messages),
        ]
        if !request.system.isEmpty { body["system"] = .string(request.system) }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.parameters]
            })
        }
        if let effort = request.effort { body["output_config"] = ["effort": .string(effort)] }
        if usesRefusalFallback { body["fallbacks"] = "default" }
        return .object(body)
    }

    static func parseResponse(_ data: Data, model: String) throws -> LLMResponse {
        let json = try JSONValue.parse(data)
        guard let content = json["content"]?.arrayValue else {
            throw LLMError.badResponse(HTTPTransport.errorMessage(from: data))
        }
        var text = ""
        var calls: [LLMToolCall] = []
        for block in content {
            switch block["type"]?.stringValue {
            case "text":
                text += block["text"]?.stringValue ?? ""
            case "tool_use":
                guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { continue }
                let input = block["input"] ?? [:]
                calls.append(LLMToolCall(id: id, name: name, arguments: input, rawArguments: input.jsonString))
            default:
                break // thinking, fallback, server tool blocks: kept in providerContent
            }
        }
        let stopReason: LLMStopReason = switch json["stop_reason"]?.stringValue {
        case "end_turn", "stop_sequence": .endTurn
        case "tool_use": .toolUse
        case "max_tokens": .maxTokens
        case "refusal": .refusal
        case .some(let other): .other(other)
        case .none: .endTurn
        }
        return LLMResponse(
            turn: LLMAssistantTurn(text: text, toolCalls: calls, providerContent: .array(content)),
            stopReason: stopReason,
            usage: LLMUsage(
                inputTokens: Int(json["usage"]?["input_tokens"]?.numberValue ?? 0),
                outputTokens: Int(json["usage"]?["output_tokens"]?.numberValue ?? 0)
            ),
            model: json["model"]?.stringValue ?? model
        )
    }

    private func headers(_ request: inout URLRequest, beta: Bool) {
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if beta { request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
    }
}
