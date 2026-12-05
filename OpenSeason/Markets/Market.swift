import Foundation

/// The insurance program a household shops in. Each market supplies its own plan data,
/// premiums and wording; the rest of the app (lookups, findings, reports, chat) is shared.
enum Market: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Federal Employees Health Benefits, from OPM's public use files.
    case fehb

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fehb: "Federal Employees Health Benefits (FEHB)"
        }
    }

    /// For AI prompts: "You research <programName> plans".
    var programName: String {
        switch self {
        case .fehb: "US Federal Employees Health Benefits (FEHB)"
        }
    }

    /// For AI prompts: "a <adjective> health plan".
    var adjective: String {
        switch self {
        case .fehb: "US federal (FEHB)"
        }
    }

    /// Short name for rules the AI may cite, e.g. "well-established FEHB rules".
    var shortName: String {
        switch self {
        case .fehb: "FEHB"
        }
    }

    /// Who publishes the plan data, e.g. "Premiums are exact (OPM data)".
    var dataSource: String {
        switch self {
        case .fehb: "OPM"
        }
    }

    /// The official statement of benefits a family should confirm details in.
    var planDocument: String {
        switch self {
        case .fehb: "brochure"
        }
    }

    /// How often premiums are paid, e.g. "Your premium, biweekly".
    var premiumPeriod: String {
        switch self {
        case .fehb: "biweekly"
        }
    }

    var premiumPeriodsPerYear: Int {
        switch self {
        case .fehb: 26
        }
    }
}
