import Foundation

/// Market-neutral views of a plan. Each market supplies its own version; shared code calls these.
extension CatalogPlan {
    /// The market this plan comes from.
    var market: Market { marketplace == nil ? .fehb : .virginia }

    /// The plan's terms for this household. FEHB terms depend on the enrollment type; a marketplace
    /// quote is already for the household, so the enrollment type is ignored. With `includeTaxCredit`
    /// off, a marketplace plan is priced at its full premium (no premium tax credit).
    func terms(for enrollmentType: EnrollmentType, includeTaxCredit: Bool = true) -> PlanTerms {
        if let marketplace { return marketplaceTerms(marketplace, includeTaxCredit: includeTaxCredit) }
        return fehbTerms(for: enrollmentType)
    }

    /// How the plan is identified in its market's data, for AI prompts.
    func identityLine(for enrollmentType: EnrollmentType) -> String {
        if let marketplace { return marketplaceIdentityLine(marketplace) }
        return fehbIdentityLine(for: enrollmentType)
    }

    /// Reference details for the report's sources list.
    func sourceDetails(for enrollmentType: EnrollmentType) -> [String] {
        if let marketplace { return marketplaceSourceDetails(marketplace) }
        return fehbSourceDetails(for: enrollmentType)
    }

    /// e.g. "PPO · Traditional" (FEHB) or "HMO · Silver" (marketplace).
    var kindDescription: String {
        if let marketplace { return marketplaceKindDescription(marketplace) }
        return fehbKindDescription
    }
}
