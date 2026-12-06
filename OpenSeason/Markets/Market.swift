import Foundation

/// An insurance program a report compares plans from. Each market supplies its own plan data,
/// premiums and wording; the rest of the app (lookups, findings, reports, chat) is shared.
enum Market: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Federal Employees Health Benefits, from OPM's public use files.
    case fehb
    /// Virginia's Insurance Marketplace (the state's ACA exchange), from its guest shopping service.
    case virginia

    var id: String { rawValue }

    /// For pickers that switch between programs, e.g. "Virginia Marketplace".
    var pickerLabel: String {
        switch self {
        case .fehb: "FEHB"
        case .virginia: "Virginia Marketplace"
        }
    }

    var displayName: String {
        switch self {
        case .fehb: "Federal Employees Health Benefits (FEHB)"
        case .virginia: "Virginia's Insurance Marketplace"
        }
    }

    /// For AI prompts: "You research <programName> plans".
    var programName: String {
        switch self {
        case .fehb: "US Federal Employees Health Benefits (FEHB)"
        case .virginia: "Virginia's Insurance Marketplace (ACA individual and family)"
        }
    }

    /// For AI prompts: "a <adjective> health plan".
    var adjective: String {
        switch self {
        case .fehb: "US federal (FEHB)"
        case .virginia: "Virginia ACA marketplace (individual and family)"
        }
    }

    /// Short name for rules the AI may cite, e.g. "well-established FEHB rules".
    var shortName: String {
        switch self {
        case .fehb: "FEHB"
        case .virginia: "ACA marketplace"
        }
    }

    /// Who publishes the plan data, e.g. "Premiums are exact (OPM data)".
    var dataSource: String {
        switch self {
        case .fehb: "OPM"
        case .virginia: "Virginia marketplace"
        }
    }

    /// The official statement of benefits a family should confirm details in.
    var planDocument: String {
        switch self {
        case .fehb: "brochure"
        case .virginia: "summary of benefits"
        }
    }

    /// How often premiums are paid, e.g. "Your premium, biweekly".
    var premiumPeriod: String {
        switch self {
        case .fehb: "biweekly"
        case .virginia: "monthly"
        }
    }

    var premiumPeriodsPerYear: Int {
        switch self {
        case .fehb: 26
        case .virginia: 12
        }
    }

    /// What the yearly enrollment window is called, e.g. "The family will choose a plan during Open Season."
    var enrollmentPeriodName: String {
        switch self {
        case .fehb: "Open Season"
        case .virginia: "Open Enrollment"
        }
    }

    /// Why a doctor answer set on one plan applies to another, e.g. "which uses <phrase>".
    var networkSharingPhrase: String {
        switch self {
        case .fehb: "the same brochure, service area and network"
        case .virginia: "the same provider network"
        }
    }
}
