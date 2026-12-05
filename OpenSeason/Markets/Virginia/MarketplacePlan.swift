import Foundation

// Virginia's Insurance Marketplace: a plan as the marketplace quoted it for one household, and the
// bridge from its data to the market-neutral `PlanTerms`.

enum VirginiaMarketplace {
    /// The plan year the app shops for. Open Enrollment for it runs Nov 1, 2026 to Jan 29, 2027.
    static let coverageYear = 2027
    static let website = "https://www.marketplace.virginia.gov"
}

/// What the marketplace quoted for one plan and one household. Stored on `CatalogPlan.marketplace`.
/// The plan's benefit text (e.g. "$30 Copay") is in `CatalogPlan.inNetwork`, keyed by the
/// marketplace's benefit names (`MarketplaceBenefit`).
struct MarketplaceQuote: Codable, Sendable, Hashable {
    struct MemberPremium: Codable, Sendable, Hashable {
        let age: Int
        let monthlyPremium: Decimal
    }

    /// A doctor the family matched to the marketplace's provider directory, with this plan's network status.
    struct ProviderStatus: Codable, Sendable, Hashable {
        let providerID: String
        /// The name in the marketplace's directory, e.g. "Dr. Jane A Smith".
        let name: String
        let status: TriState
        /// Offices where this plan lists the doctor as in network.
        let inNetworkAddresses: [String]
        let addressCount: Int
    }

    /// The marketplace's plan ID with its variant, e.g. "88380VA0990018-01".
    let planID: String
    /// "Bronze", "Silver", "Gold", …
    let metalLevel: String
    let hsaEligible: Bool
    let networkName: String
    let householdSize: Int
    let monthlyPremiumBeforeSavings: Decimal
    /// Tax credit plus any state subsidy applied to this plan.
    let monthlySavings: Decimal
    /// What the household pays each month after savings.
    let monthlyPremium: Decimal
    let members: [MemberPremium]
    let deductible: String?
    /// A separate prescription deductible, if the plan has one.
    let drugDeductible: String?
    let outOfPocketMax: String?
    let drugOutOfPocketMax: String?
    /// The marketplace's quality rating, 1–5 stars, if rated.
    let qualityRating: String?
    let providers: [ProviderStatus]
    let coverageYear: Int
    let quotedAt: Date

    func provider(_ id: String) -> ProviderStatus? {
        providers.first { $0.providerID == id }
    }
}

/// The marketplace's benefit names for the services the app uses.
enum MarketplaceBenefit {
    static let preventiveCare = "PREVENT_SCREEN_IMMU"

    static func key(for service: CareService) -> String {
        switch service {
        case .primaryCare: "PRIMARY_VISIT"
        case .specialist: "SPECIAL_VISIT"
        case .mentalHealth: "MENTAL_HEALTH_OUT"
        case .urgentCare: "URGENT_CARE"
        case .emergency: "EMERGENCY_SERVICES"
        }
    }

    static let drugTiers: [(tier: Int, key: String, name: String)] = [
        (1, "GENERIC", "Generic"),
        (2, "PREFERRED_BRAND", "Preferred brand"),
        (3, "NON_PREFERRED_BRAND", "Non-preferred brand"),
        (4, "SPECIALTY_DRUGS", "Specialty"),
    ]

    /// Display names for the plan detail view, in the marketplace's order of importance.
    static let highlights: [(key: String, name: String)] = [
        ("PRIMARY_VISIT", "Primary care visit"),
        ("SPECIAL_VISIT", "Specialist visit"),
        ("MENTAL_HEALTH_OUT", "Mental health visit"),
        ("URGENT_CARE", "Urgent care"),
        ("EMERGENCY_SERVICES", "Emergency room"),
        ("LABORATORY_SERVICES", "Lab tests"),
        ("IMAGING_XRAY", "X-rays"),
        ("IMAGING_SCAN", "Imaging (CT, MRI, PET)"),
        ("OUTPATIENT_SURGERY_SERVICES", "Outpatient surgery"),
        ("INPATIENT_HOSPITAL_SERVICE", "Hospital stay"),
        ("PREVENT_SCREEN_IMMU", "Preventive care"),
    ]
}

extension CatalogPlan {
    /// The plan's terms from the marketplace's quote. Prices are already for this household.
    func marketplaceTerms(_ quote: MarketplaceQuote, includeTaxCredit: Bool = true) -> PlanTerms {
        let benefits = KeyBenefits(values: inNetwork)
        func usable(_ text: String?) -> String? {
            guard let text, !["not applicable", "not covered"].contains(text.lowercased()) else { return nil }
            return text
        }
        let monthly = includeTaxCredit ? quote.monthlyPremium : quote.monthlyPremiumBeforeSavings
        return PlanTerms(
            premiumPerPeriod: monthly,
            annualPremium: monthly * 12,
            missingPremiumNote: "No premium from the marketplace for this household.",
            deductible: quote.deductible,
            outOfPocketMax: quote.outOfPocketMax,
            prescriptionOutOfPocketMax: quote.drugOutOfPocketMax,
            accountType: nil,
            accountContribution: nil,
            preventiveCare: benefits[MarketplaceBenefit.preventiveCare],
            mailOrder: nil,
            costShare: Dictionary(uniqueKeysWithValues: CareService.allCases.compactMap { service in
                benefits[MarketplaceBenefit.key(for: service)].map { (service, $0) }
            }),
            drugTiers: MarketplaceBenefit.drugTiers.compactMap { tier in
                usable(benefits[tier.key]).map { PlanTerms.DrugTier(tier: tier.tier, description: "\(tier.name) - \($0)") }
            },
            prescriptionDeductible: quote.drugDeductible
        )
    }

    func marketplaceIdentityLine(_ quote: MarketplaceQuote) -> String {
        "Marketplace plan ID: \(quote.planID); metal level: \(quote.metalLevel); network: \(quote.networkName)"
    }

    func marketplaceSourceDetails(_ quote: MarketplaceQuote) -> [String] {
        ["Plan ID \(quote.planID)", "\(quote.metalLevel) plan", "network: \(quote.networkName)"]
    }

    func marketplaceKindDescription(_ quote: MarketplaceQuote) -> String {
        "\(networkType) · \(quote.metalLevel)" + (quote.hsaEligible ? " · HSA-eligible" : "")
    }
}
