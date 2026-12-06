import CryptoKit
import Foundation

/// An AI-written summary of a report.
struct ReportNarrative: Codable, Sendable, Hashable {
    /// Markdown, with family labels already replaced by names.
    var text: String
    var model: String
    var provider: String
    var createdAt: Date
    /// Hash of the report text the summary was written from, to tell when it's out of date.
    var basisHash: String
    var usage: LLMUsage
    /// Dollar amounts in the summary that don't appear anywhere in the report.
    var uncheckedAmounts: [String]
}

/// Writes the "Our take" summary from the report's own text. No tools, no web: the model
/// may only use what the report says.
struct ReportWriter: Sendable {
    let client: any LLMClient
    let providerSummary: String
    var market: Market = .fehb

    static func system(for market: Market) -> String { """
    You help a family choose a \(market.adjective) health plan. You are given their comparison report. \
    Write a short, plain-English summary for them.

    Rules:
    - Use only facts and numbers that appear in the report. Do not add outside knowledge about plans, drugs, \
    or doctors. Do not invent or estimate new numbers; you may restate the report's numbers.
    - Refer to family members exactly by the labels the report uses, e.g. "Spouse (49)".
    - Be honest about uncertainty: say when something is "unknown" or only "likely", when a drug needs prior \
    approval, and when costs could not be estimated.
    - This is a plan comparison, not medical advice.
    - Format in Markdown with exactly these four parts, each a bold label followed by text or bullets:
      **Recommendation:** one or two sentences naming the plan you'd lean toward (or saying it's a close call).
      **Why:** 2–4 bullets with the deciding facts.
      **Watch out for:** 1–4 bullets on risks and unknowns.
      **Before you enroll:** 2–5 short checklist items (things to confirm, e.g. call a doctor's office).
    - No headings, no tables. About 200–350 words.
    """ }

    func write(report markdown: String, aliases: [String: String]) async throws -> ReportNarrative {
        let response = try await client.send(LLMRequest(
            system: Self.system(for: market),
            messages: [.user("Here is the report:\n\n" + markdown)],
            maxTokens: 8_000,
            effort: "medium"
        ))
        if response.stopReason == .refusal { throw LLMError.refusal }
        let raw = response.turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw LLMError.badResponse("the model returned no summary") }

        return ReportNarrative(
            text: Self.restoreNames(in: Self.flattenHeadings(raw), aliases: aliases),
            model: response.model,
            provider: providerSummary,
            createdAt: .now,
            basisHash: Self.hash(markdown),
            usage: response.usage,
            uncheckedAmounts: Self.uncheckedAmounts(in: raw, source: markdown)
        )
    }

    // MARK: - Helpers

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Dollar amounts in the summary that the report doesn't contain (ignoring commas and cents of .00).
    static func uncheckedAmounts(in summary: String, source: String) -> [String] {
        let known = Set(amounts(in: source).map(normalize))
        var seen = Set<String>()
        return amounts(in: summary).filter { amount in
            !known.contains(normalize(amount)) && seen.insert(normalize(amount)).inserted
        }
    }

    static func amounts(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\$\d[\d,]*(?:\.\d+)?"#) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]).trimmingCharacters(in: CharacterSet(charactersIn: ".,")) }
        }
    }

    static func normalize(_ amount: String) -> String {
        var digits = amount.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        if digits.hasSuffix(".00") { digits.removeLast(3) }
        return digits
    }

    /// The summary sits under the report's own heading, so any headings become bold lines.
    static func flattenHeadings(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { return line }
            let title = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? "" : "**\(title)**"
        }.joined(separator: "\n")
    }

    /// Replaces labels like "Spouse (49)" with names, longest labels first.
    static func restoreNames(in text: String, aliases: [String: String]) -> String {
        aliases.sorted { $0.key.count > $1.key.count }.reduce(text) { result, alias in
            result.replacingOccurrences(of: alias.key, with: alias.value)
        }
    }
}

extension ReportSnapshot {
    /// A copy with family names replaced by role labels such as "Spouse (49)", for sending to
    /// a model. `aliases` maps each label back to the name.
    func anonymized() -> (snapshot: ReportSnapshot, aliases: [String: String]) {
        var labels: [String: String] = [:] // name → label
        var used = Set<String>()
        for person in family {
            let role = switch person.relationship {
            case .planHolder: "Plan holder"
            case .spouse: "Spouse"
            case .child: "Child"
            case .other: "Family member"
            }
            var label = "\(role) (\(person.age))"
            var counter = 2
            while used.contains(label) {
                label = "\(role) \(counter) (\(person.age))"
                counter += 1
            }
            used.insert(label)
            labels[person.name] = label
        }
        let relabel: ([String]) -> [String] = { names in names.map { labels[$0] ?? "Family member" } }

        var copy = self
        copy.family = family.map { Person(name: labels[$0.name] ?? "Family member", relationship: $0.relationship, age: $0.age) }
        copy.doctors = doctors.map {
            DoctorEntry(name: $0.name, specialty: $0.specialty, practice: $0.practice, location: $0.location,
                        patients: relabel($0.patients), marketplaceProviderID: $0.marketplaceProviderID)
        }
        copy.medications = medications.map {
            MedicationEntry(name: $0.name, dosage: $0.dosage, notes: $0.notes, takenBy: relabel($0.takenBy),
                            fillsPerYear: $0.fillsPerYear, pricePerFill: $0.pricePerFill)
        }
        return (copy, Dictionary(labels.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first }))
    }
}
