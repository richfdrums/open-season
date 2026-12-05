import Foundation

/// What the member pays for one service, parsed from OPM text such as
/// "$35 Copayment", "20% Coinsurance", "Member Pays Nothing".
enum CostShare: Equatable, Sendable {
    case copay(Decimal)
    /// Fraction of the allowed amount, e.g. 0.2 for 20%. The deductible applies first.
    case coinsurance(Decimal)
    case nothing
    /// Text we can't turn into a number (e.g. "Not Covered", "Covered", empty).
    case unknown(String)

    init(opmText: String?) {
        let text = (opmText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        if lower.contains("pays nothing") || lower == "$0" || lower == "$0 copayment" || lower == "0%" {
            self = .nothing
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
