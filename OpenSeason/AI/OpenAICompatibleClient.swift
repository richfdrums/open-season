import Foundation

/// OpenAI-style Chat Completions: OpenRouter, Amazon Bedrock's OpenAI-compatible endpoint,
/// and any other provider that speaks the same API.
struct OpenAICompatibleClient: LLMClient {
    let baseURL: URL
    /// Where to list models, if different from `baseURL/models`.
    let modelsURL: URL?
    let model: String
    let apiKey: String?
    /// "max_tokens" for most providers; some (e.g. Bedrock) prefer "max_completion_tokens".
    var maxTokensField = "max_tokens"
    var transport = HTTPTransport()
    var timeout: TimeInterval = 300

    func send(_ request: LLMRequest) async throws -> LLMResponse {
        let data = try await transport.send(try urlRequest(for: request))
        return try Self.parseResponse(data, model: model)
    }

    /// Streams text replies. Requests with tools use `send`, since chat needs no tools.
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        guard request.tools.isEmpty else { return sendAsStream(request) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var urlRequest = try urlRequest(for: request)
                    if case .object(var body) = body(for: request) {
                        body["stream"] = true
                        body["stream_options"] = ["include_usage": true]
                        urlRequest.httpBody = try JSONValue.object(body).jsonData()
                    }
                    let bytes = try await ServerSentEvents.open(urlRequest, session: transport.session)
                    var text = ""
                    var finishReason: String?
                    var usage = LLMUsage()
                    var model = self.model
                    for try await event in ServerSentEvents.payloads(bytes) {
                        if let error = event["error"] {
                            throw LLMError.badResponse(error["message"]?.stringValue ?? error.jsonString)
                        }
                        if let name = event["model"]?.stringValue { model = name }
                        let choice = event["choices"]?[0]
                        if let delta = choice?["delta"]?["content"]?.stringValue, !delta.isEmpty {
                            text += delta
                            continuation.yield(.text(delta))
                        }
                        if let reason = choice?["finish_reason"]?.stringValue { finishReason = reason }
                        if let usageJSON = event["usage"], usageJSON != .null { usage = Self.parseUsage(usageJSON) }
                    }
                    let stopReason: LLMStopReason = switch finishReason {
                    case "length": .maxTokens
                    case "content_filter": .refusal
                    case "stop", .none: .endTurn
                    case .some(let other): .other(other)
                    }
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

    private func sendAsStream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let response = try await send(request)
                    continuation.yield(.done(response))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func listModels() async throws -> [LLMModelInfo] {
        var request = URLRequest(url: modelsURL ?? baseURL.appendingAPIPath("models"), timeoutInterval: 30)
        authorize(&request)
        return try Self.parseModels(try await transport.send(request))
    }

    // MARK: - Wire format

    func urlRequest(for request: LLMRequest) throws -> URLRequest {
        var urlRequest = URLRequest(url: baseURL.appendingAPIPath("chat/completions"), timeoutInterval: timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&urlRequest)
        urlRequest.httpBody = try body(for: request).jsonData()
        return urlRequest
    }

    func body(for request: LLMRequest) -> JSONValue {
        var messages: [JSONValue] = []
        if !request.system.isEmpty {
            messages.append(["role": "system", "content": .string(request.system)])
        }
        for message in request.messages {
            switch message {
            case .user(let text):
                messages.append(["role": "user", "content": .string(text)])
            case .assistant(let turn):
                // Empty string, not null: some servers reject null content.
                var object: [String: JSONValue] = [
                    "role": "assistant",
                    "content": .string(turn.text),
                ]
                if !turn.toolCalls.isEmpty {
                    object["tool_calls"] = .array(turn.toolCalls.map { call in
                        [
                            "id": .string(call.id),
                            "type": "function",
                            "function": ["name": .string(call.name), "arguments": .string(call.rawArguments)],
                        ]
                    })
                }
                messages.append(.object(object))
            case .toolResults(let results):
                for result in results {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": .string(result.callID),
                        "content": .string(result.isError ? "Error: \(result.content)" : result.content),
                    ])
                }
            }
        }

        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages),
            maxTokensField: .number(Double(request.maxTokens)),
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parameters": tool.parameters,
                    ],
                ]
            })
            body["tool_choice"] = "auto"
        }
        if isOpenRouter {
            // Claude models cache only when asked; OpenRouter places and advances the breakpoint itself.
            // DeepSeek and most others cache automatically.
            if model.hasPrefix("anthropic/") { body["cache_control"] = ["type": "ephemeral"] }
            // Keeps one conversation on the same upstream provider, so its cache is reused.
            if let sessionID = request.sessionID { body["session_id"] = .string(sessionID) }
        }
        return .object(body)
    }

    var isOpenRouter: Bool { baseURL.host()?.lowercased().hasSuffix("openrouter.ai") ?? false }

    static func parseResponse(_ data: Data, model: String) throws -> LLMResponse {
        let json = try JSONValue.parse(data)
        guard let choice = json["choices"]?[0], let message = choice["message"] else {
            throw LLMError.badResponse(HTTPTransport.errorMessage(from: data))
        }

        let text: String = {
            if let text = message["content"]?.stringValue { return text }
            // Some providers return content as an array of parts.
            return message["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined() ?? ""
        }()

        let calls: [LLMToolCall] = (message["tool_calls"]?.arrayValue ?? []).enumerated().compactMap { index, call in
            guard let name = call["function"]?["name"]?.stringValue else { return nil }
            let rawArguments: String
            switch call["function"]?["arguments"] {
            case .string(let text): rawArguments = text
            case .some(let value): rawArguments = value.jsonString // some servers send an object
            case .none: rawArguments = "{}"
            }
            let id = call["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "call_\(index)_\(UUID().uuidString.prefix(8))"
            return LLMToolCall(
                id: id, name: name,
                arguments: (try? JSONValue.parse(rawArguments.isEmpty ? "{}" : rawArguments)) ?? .null,
                rawArguments: rawArguments
            )
        }

        let stopReason: LLMStopReason = switch choice["finish_reason"]?.stringValue {
        case "stop": calls.isEmpty ? .endTurn : .toolUse
        case "tool_calls", "function_call": .toolUse
        case "length": .maxTokens
        case "content_filter": .refusal
        case .some(let other): calls.isEmpty ? .other(other) : .toolUse
        case .none: calls.isEmpty ? .endTurn : .toolUse
        }

        let usage = parseUsage(json["usage"])
        return LLMResponse(
            turn: LLMAssistantTurn(text: text, toolCalls: calls, providerContent: nil),
            stopReason: stopReason,
            usage: usage,
            model: json["model"]?.stringValue ?? model
        )
    }

    static func parseUsage(_ usageJSON: JSONValue?) -> LLMUsage {
        LLMUsage(
            inputTokens: Int(usageJSON?["prompt_tokens"]?.numberValue ?? 0),
            outputTokens: Int(usageJSON?["completion_tokens"]?.numberValue ?? 0),
            cachedInputTokens: usageJSON?["prompt_tokens_details"]?["cached_tokens"]?.numberValue.map { Int($0) },
            cost: usageJSON?["cost"]?.numberValue // OpenRouter: credits charged for this request
        )
    }

    /// Reads `{"data": [{"id": ...}]}`, plus OpenRouter's metadata when present:
    /// `pricing.prompt` / `pricing.completion` (dollars per token, as strings),
    /// `supported_parameters` (contains "tools"), and `context_length`.
    static func parseModels(_ data: Data) throws -> [LLMModelInfo] {
        let json = try JSONValue.parse(data)
        guard let list = json["data"]?.arrayValue ?? json["models"]?.arrayValue else {
            throw LLMError.badResponse("no model list")
        }
        return list.compactMap { entry in
            guard let id = entry["id"]?.stringValue ?? entry["name"]?.stringValue else { return nil }
            let input = entry["pricing"]?["prompt"]?.numberValue.map { $0 * 1_000_000 }
            let output = entry["pricing"]?["completion"]?.numberValue.map { $0 * 1_000_000 }
            let isFree: Bool? = (input != nil && output != nil) ? (input == 0 && output == 0) : nil
            let parameters = entry["supported_parameters"]?.arrayValue?.compactMap(\.stringValue)
            return LLMModelInfo(
                id: id,
                name: entry["name"]?.stringValue,
                isFree: isFree,
                supportsTools: parameters.map { $0.contains("tools") },
                inputPricePerMillion: input,
                outputPricePerMillion: output,
                contextLength: entry["context_length"]?.numberValue.map { Int($0) }
            )
        }
        .sorted { $0.id < $1.id }
    }

    private func authorize(_ request: inout URLRequest) {
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
    }
}
