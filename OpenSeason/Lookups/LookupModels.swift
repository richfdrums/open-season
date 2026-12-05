import Foundation

enum TriState: String, Codable, Sendable, Hashable, CaseIterable {
    case yes
    case no
    case unknown

    init(_ value: JSONValue?) {
        switch value?.stringValue?.lowercased() ?? value?.boolValue.map({ $0 ? "yes" : "no" }) {
        case "yes", "true", "covered", "in-network", "in_network": self = .yes
        case "no", "false", "not covered", "out-of-network": self = .no
        default: self = .unknown
        }
    }
}

/// How much to trust a finding.
/// - verified: an official plan document fetched during the lookup states it (with a quote we checked).
/// - likely: indirect evidence.
/// - unknown: not found.
enum Confidence: String, Codable, Sendable, Hashable, CaseIterable {
    case verified
    case likely
    case unknown

    init(_ value: JSONValue?) {
        self = Confidence(rawValue: value?.stringValue?.lowercased() ?? "") ?? .unknown
    }

    var displayName: String {
        switch self {
        case .verified: "Verified"
        case .likely: "Likely"
        case .unknown: "Unknown"
        }
    }
}

struct MedicationFinding: Codable, Sendable, Hashable {
    var medication: String
    var covered: TriState
    var tier: String?
    /// Matches OPM's tiers 0–5 when the plan uses them.
    var tierNumber: Int?
    var priorAuthorization: TriState
    var stepTherapy: TriState
    var quantityLimit: TriState
    /// What the member pays per fill, only when a plan document states it.
    var memberCostPerFill: Decimal?
    var costNote: String?
    var alternatives: String?
    var sourceURL: String?
    var sourceQuote: String?
    var confidence: Confidence
    var notes: String
    /// Set when the app changed the finding (e.g. downgraded an unsupported "verified").
    var validationNote: String?
    /// True when the family set this answer themselves (see `FindingOverride`).
    var userConfirmed: Bool?
    var userNote: String?
    /// True when the app filled this in because the model never recorded the item.
    var placeholder: Bool?

    static func notFound(_ medication: String, note: String) -> MedicationFinding {
        MedicationFinding(medication: medication, covered: .unknown, tier: nil, tierNumber: nil,
                          priorAuthorization: .unknown, stepTherapy: .unknown, quantityLimit: .unknown,
                          memberCostPerFill: nil, costNote: nil, alternatives: nil, sourceURL: nil,
                          sourceQuote: nil, confidence: .unknown, notes: note, validationNote: nil,
                          placeholder: true)
    }
}

struct DoctorFinding: Codable, Sendable, Hashable {
    var doctor: String
    var inNetwork: TriState
    var details: String
    var sourceURL: String?
    var sourceQuote: String?
    /// A page where the user can check for themselves.
    var checkURL: String?
    var confidence: Confidence
    var validationNote: String?
    var userConfirmed: Bool?
    var userNote: String?
    var placeholder: Bool?
    /// The option the family's answer was set on, when it's shared from another option on the same network.
    var sharedFrom: String?
    /// True when the network status comes from the marketplace's provider directory, not an AI lookup.
    var fromMarketplace: Bool? = nil

    /// The marketplace's answer for a doctor the family matched to its directory.
    static func marketplace(_ doctor: String, status: MarketplaceQuote.ProviderStatus, checkURL: String?) -> DoctorFinding {
        let details: String
        switch status.status {
        case .yes:
            let offices = status.inNetworkAddresses.isEmpty ? "" : " at \(status.inNetworkAddresses.formatted(.list(type: .and)))"
            let some = status.addressCount > status.inNetworkAddresses.count ? " (not at every office they use)" : ""
            details = "The marketplace's directory lists \(status.name) as in network\(offices)\(some)."
        case .no:
            details = "The marketplace's directory lists \(status.name) as out of network."
        case .unknown:
            details = "The marketplace's directory has no network status for \(status.name)."
        }
        return DoctorFinding(doctor: doctor, inNetwork: status.status, details: details, sourceURL: nil, sourceQuote: nil,
                             checkURL: checkURL, confidence: status.status == .unknown ? .unknown : .verified,
                             validationNote: nil, fromMarketplace: true)
    }

    static func notFound(_ doctor: String, note: String, checkURL: String?) -> DoctorFinding {
        DoctorFinding(doctor: doctor, inNetwork: .unknown, details: note, sourceURL: nil, sourceQuote: nil,
                      checkURL: checkURL, confidence: .unknown, validationNote: nil, placeholder: true)
    }
}

struct MedicationQuery: Codable, Sendable, Hashable {
    let name: String
    let dosage: String
}

struct DoctorQuery: Codable, Sendable, Hashable {
    let name: String
    let specialty: String
    let practice: String
    let location: String
}

/// What to look up for one plan. Contains no family names.
struct LookupJob: Sendable {
    let plan: CatalogPlan
    let medications: [MedicationQuery]
    let doctors: [DoctorQuery]
    let zipCode: String
    let stateCode: String
    let enrollmentType: EnrollmentType
    var market: Market = .fehb
}

struct PlanLookupResult: Codable, Sendable, Hashable {
    let planKey: String
    let planName: String
    var medications: [MedicationFinding]
    var doctors: [DoctorFinding]
    var model: String
    var usage: LLMUsage
    var turns: Int
    var startedAt: Date
    var finishedAt: Date
    var error: String?
    var log: [String]
}

/// All lookups for one report.
struct LookupRun: Codable, Sendable, Hashable {
    var provider: String
    var startedAt: Date
    var finishedAt: Date?
    var results: [PlanLookupResult]
    var problems: [String]
    /// Set when later lookups were added to this run.
    var updatedAt: Date? = nil

    func result(for planKey: String) -> PlanLookupResult? {
        results.first { $0.planKey == planKey }
    }

    var usage: LLMUsage { results.reduce(LLMUsage()) { $0 + $1.usage } }
}
