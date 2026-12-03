import Foundation

/// A billable service type the cost model counts.
enum CareService: String, Codable, Sendable, CaseIterable, Identifiable {
    case primaryCare
    case specialist
    case mentalHealth
    case urgentCare
    case emergency

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .primaryCare: "Primary care visits"
        case .specialist: "Specialist visits"
        case .mentalHealth: "Mental health visits"
        case .urgentCare: "Urgent care visits"
        case .emergency: "Emergency room visits"
        }
    }

    /// The OPM benefits column for this service.
    var benefitColumn: String {
        switch self {
        case .primaryCare: "Primary Care Office Visit"
        case .specialist: "Specialist Office Visit"
        case .mentalHealth: "Professional Services (Mental Health and Substance Use Disorder)"
        case .urgentCare: "Urgent Care"
        case .emergency: "Emergency Care"
        }
    }
}

enum UsageScenario: String, Codable, Sendable, CaseIterable, Identifiable {
    case low
    case expected

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .low: "Low use"
        case .expected: "Expected use"
        }
    }
}

/// How much care the whole household expects in a year, and what a visit costs
/// before insurance (used for coinsurance and deductibles).
struct UsageAssumptions: Codable, Sendable, Hashable {
    struct ServiceAssumption: Codable, Sendable, Hashable {
        var lowVisits: Int
        var expectedVisits: Int
        /// Typical allowed amount (the plan's negotiated price) for one visit.
        var allowedCost: Decimal

        func visits(_ scenario: UsageScenario) -> Int {
            switch scenario {
            case .low: lowVisits
            case .expected: expectedVisits
            }
        }
    }

    var services: [CareService: ServiceAssumption]

    subscript(service: CareService) -> ServiceAssumption {
        get { services[service] ?? ServiceAssumption(lowVisits: 0, expectedVisits: 0, allowedCost: 0) }
        set { services[service] = newValue }
    }

    /// Defaults for a family of four.
    static let defaults = UsageAssumptions(services: [
        .primaryCare: ServiceAssumption(lowVisits: 4, expectedVisits: 8, allowedCost: 150),
        .specialist: ServiceAssumption(lowVisits: 2, expectedVisits: 8, allowedCost: 250),
        .mentalHealth: ServiceAssumption(lowVisits: 0, expectedVisits: 6, allowedCost: 150),
        .urgentCare: ServiceAssumption(lowVisits: 1, expectedVisits: 2, allowedCost: 200),
        .emergency: ServiceAssumption(lowVisits: 0, expectedVisits: 0, allowedCost: 2500),
    ])
}
