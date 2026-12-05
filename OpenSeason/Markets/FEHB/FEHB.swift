import Foundation

// FEHB-specific types and the bridge from OPM's plan data to the market-neutral `PlanTerms`.

/// FEHB enrollment type. Premiums depend on it.
enum EnrollmentType: String, CaseIterable, Identifiable, Codable, Sendable {
    case selfOnly
    case selfPlusOne
    case selfAndFamily

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .selfOnly: "Self Only"
        case .selfPlusOne: "Self Plus One"
        case .selfAndFamily: "Self and Family"
        }
    }
}

struct EnrollmentCodes: Codable, Sendable, Hashable {
    var selfOnly: String?
    var selfPlusOne: String?
    var selfAndFamily: String?

    subscript(type: EnrollmentType) -> String? {
        get {
            switch type {
            case .selfOnly: selfOnly
            case .selfPlusOne: selfPlusOne
            case .selfAndFamily: selfAndFamily
            }
        }
        set {
            switch type {
            case .selfOnly: selfOnly = newValue
            case .selfPlusOne: selfPlusOne = newValue
            case .selfAndFamily: selfAndFamily = newValue
            }
        }
    }

    var all: [String] { [selfOnly, selfPlusOne, selfAndFamily].compactMap(\.self) }
}

enum PayFrequency: String, Codable, Sendable, Hashable, CaseIterable {
    case biweekly = "Biweekly"
    case monthly = "Monthly"
    case everyFourWeeks = "Every Four weeks"
    case semiMonthly = "Semi-Monthly"
}

struct PlanRate: Codable, Sendable, Hashable {
    /// OPM's rate type for non-postal active employees.
    static let activeEmployeeRateType = "NP Active"

    let rateType: String
    let enrollmentType: EnrollmentType
    let frequency: PayFrequency
    let employeePays: Decimal?
    let governmentPays: Decimal?
}

extension EnrollmentType {
    /// Parses OPM labels: "Self", "Self Only", "Self Plus One", "Self & Family", "Self and Family".
    init?(opmLabel: String) {
        switch opmLabel.normalizedKey {
        case "self", "self only": self = .selfOnly
        case "self plus one", "self + one", "self+one": self = .selfPlusOne
        case "self & family", "self and family": self = .selfAndFamily
        default: return nil
        }
    }
}

extension CareService {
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

extension CatalogPlan {
    /// The plan's terms for a household with this enrollment type, from OPM's benefit columns.
    func fehbTerms(for enrollmentType: EnrollmentType) -> PlanTerms {
        let benefits = self.benefits
        return PlanTerms(
            premiumPerPeriod: rate(for: enrollmentType)?.employeePays,
            annualPremium: annualEmployeePremium(for: enrollmentType),
            missingPremiumNote: "No active-employee premium in OPM data for \(enrollmentType.displayName).",
            deductible: benefits.deductible(for: enrollmentType),
            outOfPocketMax: benefits.outOfPocketMaximum(for: enrollmentType),
            prescriptionOutOfPocketMax: benefits.prescriptionOutOfPocketMaximum(for: enrollmentType),
            accountType: benefits.accountType,
            accountContribution: benefits["Medical account contribution (\(KeyBenefits.label(enrollmentType)))"],
            preventiveCare: benefits.preventiveCare,
            mailOrder: benefits.mailOrder,
            costShare: Dictionary(uniqueKeysWithValues: CareService.allCases.compactMap { service in
                benefits[service.benefitColumn].map { (service, $0) }
            }),
            drugTiers: benefits.drugTiers.map { PlanTerms.DrugTier(tier: $0.tier, description: $0.description) }
        )
    }

    /// How the plan is identified in OPM's data, for AI prompts.
    func fehbIdentityLine(for enrollmentType: EnrollmentType) -> String {
        "Plan code: \(planCode); enrollment code: \(enrollmentCodes[enrollmentType] ?? "—"); brochure \(brochureNumber)"
    }

    /// Reference details for the report's sources list, e.g. "Brochure RI 71-005, enrollment code 112".
    func fehbSourceDetails(for enrollmentType: EnrollmentType) -> [String] {
        ["Brochure \(brochureNumber)", "enrollment code \(enrollmentCodes[enrollmentType] ?? "—")"]
    }

    /// e.g. "PPO · Traditional".
    var fehbKindDescription: String { "\(networkType) · \(optionType)" }
}
