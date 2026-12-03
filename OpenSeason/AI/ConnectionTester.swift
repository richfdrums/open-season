import Foundation

/// One result of "Test Connection".
struct ConnectionCheck: Identifiable, Sendable, Hashable {
    let id = UUID()
    let title: String
    let passed: Bool
    let detail: String
}

/// Checks that a provider answers, and that it can call tools (needed for lookups).
enum ConnectionTester {
    static let toolName = "record_value"

    static func run(_ client: any LLMClient) async -> [ConnectionCheck] {
        var checks: [ConnectionCheck] = []

        // 1. A plain reply.
        let start = Date.now
        do {
            let response = try await client.send(LLMRequest(
                system: "You are a connection test. Follow instructions exactly.",
                messages: [.user("Reply with the single word OK.")],
                maxTokens: 2_000
            ))
            let reply = response.turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            checks.append(ConnectionCheck(
                title: "Reply",
                passed: !reply.isEmpty,
                detail: reply.isEmpty
                    ? "The model returned no text (stop reason: \(response.stopReason))."
                    : "“\(reply.prefix(60))” from \(response.model) in \(elapsed(since: start))."
            ))
        } catch {
            checks.append(ConnectionCheck(title: "Reply", passed: false, detail: error.localizedDescription))
            return checks
        }

        // 2. A tool call, then a reply to the tool result.
        let toolStart = Date.now
        let tool = LLMToolDefinition(
            name: toolName,
            description: "Records a value for the connection test.",
            parameters: [
                "type": "object",
                "properties": ["value": ["type": "string", "description": "The value to record."]],
                "required": ["value"],
                "additionalProperties": false,
            ]
        )
        do {
            var request = LLMRequest(
                system: "You are a connection test. Use tools when asked.",
                messages: [.user("Call the \(toolName) tool with value set to \"ping\".")],
                tools: [tool],
                maxTokens: 2_000
            )
            let first = try await client.send(request)
            guard let call = first.turn.toolCalls.first(where: { $0.name == toolName }) else {
                checks.append(ConnectionCheck(
                    title: "Tool calling", passed: false,
                    detail: "The model did not call the tool, so it can't do lookups. It said: “\(first.turn.text.prefix(80))”"
                ))
                return checks
            }
            guard call.arguments["value"]?.stringValue?.lowercased() == "ping" else {
                checks.append(ConnectionCheck(
                    title: "Tool calling", passed: false,
                    detail: "The tool call had unexpected arguments: \(call.rawArguments.prefix(120))"
                ))
                return checks
            }
            request.messages.append(.assistant(first.turn))
            request.messages.append(.toolResults([
                LLMToolResult(callID: call.id, name: call.name, content: "Recorded.", isError: false),
            ]))
            let second = try await client.send(request)
            let finished = !second.turn.text.isEmpty || second.stopReason == .endTurn
            checks.append(ConnectionCheck(
                title: "Tool calling",
                passed: finished,
                detail: finished
                    ? "Called \(toolName) and handled the result in \(elapsed(since: toolStart))."
                    : "Called the tool but didn't finish after the result (stop reason: \(second.stopReason))."
            ))
        } catch {
            checks.append(ConnectionCheck(title: "Tool calling", passed: false, detail: error.localizedDescription))
        }
        return checks
    }

    private static func elapsed(since start: Date) -> String {
        Duration.seconds(Date.now.timeIntervalSince(start)).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))
    }
}
