import Foundation

/// One message in a report's "Ask AI" chat.
struct ChatMessage: Codable, Sendable, Hashable, Identifiable {
    enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    var id = UUID()
    var role: Role
    /// As sent to or received from the model: family members appear as labels like "Spouse (49)".
    var text: String
    var createdAt = Date.now
    var model: String? = nil
    var usage: LLMUsage? = nil
    /// The reply was cut off (stopped, or it hit the length limit).
    var incomplete: Bool? = nil
}

/// Builds chat requests from a report. The model gets the report's anonymized text and the
/// conversation, and no tools: answers come from the report plus general insurance knowledge.
enum ReportChat {
    static func system(for market: Market) -> String { """
    You answer a family's questions about their \(market.adjective) health plan comparison report, which is \
    included below. The family will choose a plan during \(market.enrollmentPeriodName).

    Rules:
    - Base answers on the report. Use its numbers and findings. Do not invent plan-specific facts (premiums, \
    copays, drug tiers, network status, coverage rules) that the report doesn't contain. If the report doesn't \
    say, say so, and suggest where to check: the plan's \(market.planDocument), drug list, or provider directory, or a call \
    to the plan.
    - You may explain how health insurance works in general (deductibles, coinsurance, out-of-pocket maximums, \
    prior approval, HSAs and HRAs) and well-established \(market.shortName) rules. Say when something is general knowledge \
    rather than from the report.
    - You may do arithmetic with the report's numbers. Show the calculation briefly.
    - Refer to family members exactly by the report's labels, e.g. "Spouse (49)".
    - Be honest about uncertainty: findings marked "unknown" or "likely", drugs that need prior approval, and \
    costs the report could not estimate.
    - This is help comparing plans, not medical advice.
    - Be concise and plain. Use short paragraphs and bullet lists. No tables and no headings.
    """ }

    static func request(report markdown: String, messages: [ChatMessage], sessionID: String?,
                        market: Market = .fehb) -> LLMRequest {
        LLMRequest(
            system: system(for: market) + "\n\n<report>\n" + markdown + "\n</report>",
            messages: merged(messages).map { message in
                message.role == .user
                    ? .user(message.text)
                    : .assistant(LLMAssistantTurn(text: message.text, toolCalls: [], providerContent: nil))
            },
            maxTokens: 4_000,
            effort: "medium",
            sessionID: sessionID
        )
    }

    /// Joins back-to-back messages from the same side (e.g. a question whose reply failed, then
    /// another question), since some providers require turns to alternate.
    static func merged(_ messages: [ChatMessage]) -> [ChatMessage] {
        var result: [ChatMessage] = []
        for message in messages where !message.text.isEmpty {
            if let last = result.last, last.role == message.role {
                result[result.count - 1].text += "\n\n" + message.text
            } else {
                result.append(message)
            }
        }
        return result
    }

    /// Replaces family names typed in a question with the report's labels (whole words, any
    /// capitalization), so names never reach the model. `aliases` maps label → name.
    static func anonymize(_ text: String, aliases: [String: String]) -> String {
        aliases
            .filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.value.count > $1.value.count }
            .reduce(text) { result, alias in
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: alias.value) + "\\b"
                return result.replacingOccurrences(
                    of: pattern,
                    with: NSRegularExpression.escapedTemplate(for: alias.key),
                    options: [.regularExpression, .caseInsensitive]
                )
            }
    }

    /// Text for display: names restored, headings made bold, and list markers drawn as bullets.
    static func displayText(_ text: String, aliases: [String: String]) -> String {
        let restored = ReportWriter.restoreNames(in: ReportWriter.flattenHeadings(text), aliases: aliases)
        return restored.components(separatedBy: "\n").map { line in
            let indent = line.prefix { $0 == " " }
            let rest = line.dropFirst(indent.count)
            if rest.hasPrefix("- ") || rest.hasPrefix("* ") { return indent + "• " + rest.dropFirst(2) }
            return line
        }.joined(separator: "\n")
    }

    /// Bold, italics, code and links rendered; everything else kept as written.
    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}
