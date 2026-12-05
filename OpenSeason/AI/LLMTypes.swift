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
    /// Identifies one conversation (OpenRouter uses it to keep a cache warm on one provider).
    var sessionID: String?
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
    /// Input tokens read from the provider's prompt cache, when reported.
    var cachedInputTokens: Int? = nil
    /// What the provider charged, when it says (OpenRouter: credits, which are dollars).
    var cost: Double? = nil

    static func + (lhs: LLMUsage, rhs: LLMUsage) -> LLMUsage {
        func add<T: AdditiveArithmetic>(_ a: T?, _ b: T?) -> T? {
            a == nil && b == nil ? nil : (a ?? .zero) + (b ?? .zero)
        }
        return LLMUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cachedInputTokens: add(lhs.cachedInputTokens, rhs.cachedInputTokens),
            cost: add(lhs.cost, rhs.cost)
        )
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
    var inputPricePerMillion: Double? = nil
    var outputPricePerMillion: Double? = nil
    var contextLength: Int? = nil

    /// "$0.05 / $0.48 per M", or nil if the provider doesn't publish prices.
    var priceLabel: String? {
        guard let input = inputPricePerMillion, let output = outputPricePerMillion else { return nil }
        if input == 0 && output == 0 { return "free" }
        let money = { (value: Double) in value.formatted(.currency(code: "USD").precision(.fractionLength(2...3))) }
        return "\(money(input)) / \(money(output)) per M"
    }
}

/// Pieces of a streamed reply: text as it arrives, then the complete response.
enum LLMStreamEvent: Sendable {
    case text(String)
    case done(LLMResponse)
}

protocol LLMClient: Sendable {
    func send(_ request: LLMRequest) async throws -> LLMResponse
    func listModels() async throws -> [LLMModelInfo]
    /// Streams a text reply. Clients that can't stream send the whole reply as one piece.
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error>
}

extension LLMClient {
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let response = try await send(request)
                    if !response.turn.text.isEmpty { continuation.yield(.text(response.turn.text)) }
                    continuation.yield(.done(response))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Server-sent events: reads `data:` lines and hands each JSON payload to `handle`.
enum ServerSentEvents {
    /// Opens the request and checks the status (reading the error body on failure).
    static func open(_ request: URLRequest, session: URLSession) async throws -> URLSession.AsyncBytes {
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > 20_000 { break }
            }
            throw LLMError.http(status: status, message: HTTPTransport.errorMessage(from: body))
        }
        return bytes
    }

    /// Payloads of `data:` lines, stopping at `[DONE]`. Comment and `event:` lines are skipped.
    static func payloads(_ bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<JSONValue, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if let json = try? JSONValue.parse(Data(payload.utf8)) { continuation.yield(json) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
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
    /// Waits before retrying a dropped connection or timeout, one per attempt.
    var networkRetryDelays: [Double] = [2, 10, 30]

    func send(_ request: URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where Self.isTransient(error) && attempt < maxRetries {
                let delay = networkRetryDelays.isEmpty ? 0 : networkRetryDelays[min(attempt, networkRetryDelays.count - 1)]
                try await Task.sleep(for: .seconds(delay)) // throws if cancelled
                attempt += 1
                continue
            }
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

    /// Network failures worth another try: a dropped connection, a timeout, or a brief loss of network.
    static func isTransient(_ error: URLError) -> Bool {
        [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
         .cannotFindHost, .dnsLookupFailed].contains(error.code)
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
