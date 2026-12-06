import Foundation

/// What the member pays for one service, parsed from plan text such as OPM's
/// "$35 Copayment", "20% Coinsurance", "Member Pays Nothing", or the marketplace's
/// "$30 Copay", "$50 Copay after deductible", "No Charge after deductible".
enum CostShare: Equatable, Sendable {
    case copay(Decimal)
    /// The full cost until the deductible is met, then this copay (0 for "No Charge after deductible").
    case copayAfterDeductible(Decimal)
    /// Fraction of the allowed amount, e.g. 0.2 for 20%. The deductible applies first.
    case coinsurance(Decimal)
    case nothing
    /// Text we can't turn into a number (e.g. "Not Covered", "Covered", empty).
    case unknown(String)

    init(opmText: String?) {
        let text = (opmText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        // "First 3 visits at no charge, then $50 Copay" or "First 3 visits at $55 Copay, 35% Coinsurance
        // after deductible": the cost after the first visits is used for every visit (a slight overestimate).
        if lower.hasPrefix("first "),
           let rest = lower.range(of: "then ").map({ text[$0.upperBound...] })
               ?? lower.range(of: ", ", options: .backwards).map({ text[$0.upperBound...] }) {
            self = CostShare(opmText: String(rest))
            return
        }

        if lower.contains("pays nothing") || lower == "$0" || lower == "$0 copayment" || lower == "0%" || lower == "no charge" {
            self = .nothing
        } else if lower.hasPrefix("no charge"), lower.contains("after deductible") {
            self = .copayAfterDeductible(0)
        } else if text.hasPrefix("$"), lower.contains("after deductible"), let amount = Self.firstNumber(in: text, after: "$") {
            self = .copayAfterDeductible(amount)
        } else if let percent = Self.firstNumber(in: text, before: "%") {
            self = percent == 0 ? .nothing : .coinsurance(percent / 100)
        } else if text.hasPrefix("$"), let amount = Self.firstNumber(in: text, after: "$") {
            self = amount == 0 ? .nothing : .copay(amount)
        } else {
            self = .unknown(text)
        }
    }

    /// Parses a dollar limit: "$17,000" → 17000; "None" → 0; anything else → nil.
    static func amount(opmText: String?) -> Decimal? {
        let text = (opmText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased() == "none" { return 0 }
        guard text.hasPrefix("$") else { return nil }
        return firstNumber(in: text, after: "$")
    }

    private static func firstNumber(in text: String, after marker: Character) -> Decimal? {
        guard let start = text.firstIndex(of: marker) else { return nil }
        return number(prefixOf: text[text.index(after: start)...])
    }

    private static func firstNumber(in text: String, before marker: Character) -> Decimal? {
        guard let end = text.firstIndex(of: marker) else { return nil }
        let head = text[..<end]
        let digits = head.reversed().prefix { $0.isNumber || $0 == "." || $0 == "," }
        guard !digits.isEmpty else { return nil }
        return number(prefixOf: Substring(String(digits.reversed())))
    }

    private static func number(prefixOf text: Substring) -> Decimal? {
        let digits = text.prefix { $0.isNumber || $0 == "." || $0 == "," }.filter { $0 != "," }
        guard !digits.isEmpty else { return nil }
        return Decimal(string: String(digits), locale: Locale(identifier: "en_US_POSIX"))
    }
}
