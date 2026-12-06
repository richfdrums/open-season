import Foundation

/// What one plan costs and covers for one household, in a form every market can supply.
/// The cost engine, the report and the AI prompts read plans through this, never through a
/// market's own data format. Cost-share values are the plan's own wording, e.g. "$35 Copayment".
struct PlanTerms: Sendable, Hashable {
    struct DrugTier: Sendable, Hashable {
        let tier: Int
        let description: String
    }

    /// The household's premium per payment period (`Market.premiumPeriod`); nil if unknown.
    var premiumPerPeriod: Decimal?
    /// The household's premium for the year; nil if unknown.
    var annualPremium: Decimal?
    /// Shown when `annualPremium` is nil.
    var missingPremiumNote: String
    var deductible: String?
    var outOfPocketMax: String?
    /// A separate prescription out-of-pocket maximum, if the plan has one.
    var prescriptionOutOfPocketMax: String?
    /// e.g. "Health Savings Account"; nil or "Not Applicable" when there is none.
    var accountType: String?
    /// The yearly deposit into `accountType`.
    var accountContribution: String?
    var preventiveCare: String?
    var mailOrder: String?
    var costShare: [CareService: String]
    /// Tiers that have a value, lowest first.
    var drugTiers: [DrugTier]
    /// A separate prescription deductible, if the plan has one (not used in the cost math).
    var prescriptionDeductible: String? = nil
}
