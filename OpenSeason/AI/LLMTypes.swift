import Foundation

// Provider-neutral types for a chat model with tool calling. Each adapter
// translates them to its own wire format.

struct LLMToolDefinition: Sendable, Hashable {
    let name: String
    let description: String
    /// JSON Schema for the arguments object.
    let parameters: JSONValue
}

struct LLMToolCall: Sendable, Hashable {
    let id: String
    let name: String
    /// Parsed arguments, or `.null` if the model sent invalid JSON.
    let arguments: JSONValue
    /// The arguments exactly as the model sent them.
    let rawArguments: String

    var hasValidArguments: Bool {
        if case .object = arguments { return true }
        return false
    }
}

struct LLMToolResult: Sendable, Hashable {
    let callID: String
    let name: String
    let content: String
    let isError: Bool
}

struct LLMAssistantTurn: Sendable, Hashable {
    var text: String
    var toolCalls: [LLMToolCall]
    /// The provider's raw content (e.g. Anthropic content blocks, including
    /// thinking blocks), sent back unchanged on the next request.
    var providerContent: JSONValue?
}

enum LLMMessage: Sendable, Hashable {
    case user(String)
    case assistant(LLMAssistantTurn)
    case toolResults([LLMToolResult])
}

struct LLMRequest: Sendable {
    var system: String
    var messages: [LLMMessage]
    var tools: [LLMToolDefinition] = []
    var maxTokens: Int = 16_000
    /// Reasoning effort, where the provider supports it ("low" … "max").
    var effort: String?
}

enum LLMStopReason: Sendable, Hashable {
    case endTurn
    case toolUse
    case maxTokens
    case refusal
    case other(String)
}

struct LLMUsage: Sendable, Hashable, Codable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0

    static func + (lhs: LLMUsage, rhs: LLMUsage) -> LLMUsage {
        LLMUsage(inputTokens: lhs.inputTokens + rhs.inputTokens, outputTokens: lhs.outputTokens + rhs.outputTokens)
    }
}

struct LLMResponse: Sendable {
    let turn: LLMAssistantTurn
    let stopReason: LLMStopReason
    let usage: LLMUsage
    let model: String
}

struct LLMModelInfo: Sendable, Hashable, Identifiable {
    var id: String
    var name: String?
    /// Nil when the provider doesn't say.
    var isFree: Bool?
    var supportsTools: Bool?
}

protocol LLMClient: Sendable {
    func send(_ request: LLMRequest) async throws -> LLMResponse
    func listModels() async throws -> [LLMModelInfo]
}

enum LLMError: LocalizedError, Equatable {
    case missingAPIKey(String)
    case invalidURL(String)
    case http(status: Int, message: String)
    case badResponse(String)
    case refusal

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): "No API key saved for \(provider). Add one in Settings → AI."
        case .invalidURL(let url): "Invalid URL: \(url)"
        case .http(let status, let message): "HTTP \(status): \(message)"
        case .badResponse(let detail): "Unexpected response from the model: \(detail)"
        case .refusal: "The model declined this request."
        }
    }
}

/// Sends HTTP requests with retries for brief rate limits and server errors.
struct HTTPTransport: Sendable {
    var session: URLSession = .shared
    var maxRetries = 3
    /// Longest server-requested wait we retry after. Longer waits (e.g. a used-up
    /// quota) fail at once, so the user sees the reason instead of a spinner.
    var maxRetryWait: Double = 20

    func send(_ request: URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if (200..<300).contains(status) { return data }

            let retryAfter = http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
            let retryable = status == 408 || status == 429 || status >= 500
            if retryable, attempt < maxRetries, (retryAfter ?? 0) <= maxRetryWait {
                let delay = min(retryAfter ?? pow(2, Double(attempt)) * 2, maxRetryWait)
                try await Task.sleep(for: .seconds(delay))
                attempt += 1
                continue
            }
            var message = Self.errorMessage(from: data)
            if let retryAfter, retryAfter > maxRetryWait {
                message += " (the server says to try again in \(Self.describeWait(retryAfter)))"
            }
            throw LLMError.http(status: status, message: message)
        }
    }

    static func describeWait(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
    }

    /// Pulls a readable message out of an error body (`{"error": {"message": ...}}` and variants).
    static func errorMessage(from data: Data) -> String {
        if let json = try? JSONValue.parse(data) {
            if let message = json["error"]?["message"]?.stringValue ?? json["error"]?.stringValue
                ?? json["message"]?.stringValue ?? json["detail"]?.stringValue {
                return message
            }
        }
        let text = String(decoding: data.prefix(500), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "No details" : text
    }
}

extension URL {
    /// Appends a path like "chat/completions" to a base URL that may or may not end in "/".
    func appendingAPIPath(_ path: String) -> URL {
        var base = absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/\(path)") ?? self
    }
}
