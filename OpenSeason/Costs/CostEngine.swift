import Foundation

/// Yearly cost estimate for one plan.
struct PlanCostEstimate: Codable, Sendable, Hashable {
    struct ServiceLine: Codable, Sendable, Hashable {
        let service: CareService
        let visits: Int
        let costShare: String
        let memberPays: Decimal
    }

    /// One medication's yearly cost on this plan, if it can be estimated.
    struct DrugLine: Codable, Sendable, Hashable {
        let medication: String
        let fillsPerYear: Int
        /// Nil when there isn't enough information (see `basis`).
        let memberPaysPerYear: Decimal?
        /// How the number was worked out, or why it couldn't be.
        let basis: String
    }

    struct ScenarioCost: Codable, Sendable, Hashable {
        let lines: [ServiceLine]
        /// Out-of-pocket for medical services and drugs, after deductibles and out-of-pocket caps.
        let outOfPocket: Decimal
        let reachedOutOfPocketMax: Bool
        /// Premium + out-of-pocket − account credit.
        let total: Decimal
    }

    let planKey: String
    /// Nil if the market's data has no premium for this household.
    let annualPremium: Decimal?
    let deductible: Decimal
    let outOfPocketMax: Decimal?
    /// Separate prescription out-of-pocket maximum, if the plan has one.
    let prescriptionOutOfPocketMax: Decimal?
    let accountType: String?
    /// HSA/HRA money the plan puts in the member's account each year.
    let accountContribution: Decimal
    let scenarios: [UsageScenario: ScenarioCost]
    /// Premium + medical out-of-pocket max (+ separate Rx max) − HSA contribution.
    let worstCase: Decimal?
    let notes: [String]
    /// Optional so estimates saved before drug costs existed still load.
    var drugLines: [DrugLine]? = nil

    func total(_ scenario: UsageScenario) -> Decimal? {
        annualPremium == nil ? nil : scenarios[scenario]?.total
    }

    /// Sum of the drug costs that could be estimated (before out-of-pocket caps).
    var knownDrugCost: Decimal {
        (drugLines ?? []).compactMap(\.memberPaysPerYear).reduce(0, +)
    }

    /// Medications whose cost couldn't be estimated.
    var unpricedDrugs: [String] {
        (drugLines ?? []).filter { $0.memberPaysPerYear == nil }.map(\.medication)
    }
}

/// Deterministic cost model. The rules are simple on purpose, and the report states them.
///
/// - Copays: the member pays the copay; the deductible does not apply.
/// - Coinsurance: the member pays the full allowed cost until the deductible is met,
///   then the coinsurance percentage.
/// - Drugs: the plan's stated cost per fill if a lookup found one; otherwise the copay or
///   coinsurance of the drug's tier. Coinsurance needs a price per fill.
/// - Out-of-pocket spending is capped at the plan's out-of-pocket maximum. If the plan has a
///   separate prescription maximum, drugs are capped by that instead.
/// - HSA contributions count as money back. HRA contributions can only pay
///   out-of-pocket costs, so they offset at most what was spent.
enum CostEngine {
    static func estimate(
        plan: CatalogPlan,
        enrollmentType: EnrollmentType,
        usage: UsageAssumptions,
        medications: [ReportSnapshot.MedicationEntry] = [],
        findings: [MedicationFinding] = [],
        includeTaxCredit: Bool = true
    ) -> PlanCostEstimate {
        estimate(planKey: plan.key, terms: plan.terms(for: enrollmentType, includeTaxCredit: includeTaxCredit), usage: usage,
                 medications: medications, findings: findings)
    }

    /// The estimate for any market's plan, from its `PlanTerms`.
    static func estimate(
        planKey: String,
        terms: PlanTerms,
        usage: UsageAssumptions,
        medications: [ReportSnapshot.MedicationEntry] = [],
        findings: [MedicationFinding] = []
    ) -> PlanCostEstimate {
        var notes: [String] = []

        let premium = terms.annualPremium
        if premium == nil { notes.append(terms.missingPremiumNote) }

        let deductible = CostShare.amount(opmText: terms.deductible) ?? 0
        let outOfPocketMax = CostShare.amount(opmText: terms.outOfPocketMax)
        if outOfPocketMax == nil { notes.append("Out-of-pocket maximum not found; costs are not capped.") }
        let rxMax = CostShare.amount(opmText: terms.prescriptionOutOfPocketMax)
            .flatMap { $0 > 0 ? $0 : nil }

        let accountType = terms.accountType.flatMap { $0.lowercased().contains("not applicable") ? nil : $0 }
        let contribution = accountType == nil
            ? 0
            : CostShare.amount(opmText: terms.accountContribution) ?? 0
        let isHSA = accountType?.lowercased().contains("savings") ?? false

        let drugLines = medications.map { drugLine(for: $0, terms: terms, findings: findings) }
        let drugCost = drugLines.compactMap(\.memberPaysPerYear).reduce(0, +)

        var scenarios: [UsageScenario: PlanCostEstimate.ScenarioCost] = [:]
        for scenario in UsageScenario.allCases {
            var deductibleLeft = deductible
            var lines: [PlanCostEstimate.ServiceLine] = []
            for service in CareService.allCases {
                let assumption = usage[service]
                let visits = assumption.visits(scenario)
                let text = terms.costShare[service]
                let share = CostShare(opmText: text)
                if case .unknown(let raw) = share, visits > 0, scenario == .expected {
                    notes.append("\(service.displayName): couldn't read \"\(raw)\"; counted the full visit cost.")
                }
                var pays: Decimal = 0
                for _ in 0..<visits {
                    switch share {
                    case .copay(let amount):
                        pays += amount
                    case .copayAfterDeductible(let amount):
                        let fromDeductible = min(deductibleLeft, assumption.allowedCost)
                        deductibleLeft -= fromDeductible
                        pays += fromDeductible < assumption.allowedCost
                            ? fromDeductible + min(amount, assumption.allowedCost - fromDeductible)
                            : fromDeductible
                    case .nothing:
                        break
                    case .coinsurance(let rate):
                        let fromDeductible = min(deductibleLeft, assumption.allowedCost)
                        deductibleLeft -= fromDeductible
                        pays += fromDeductible + (assumption.allowedCost - fromDeductible) * rate
                    case .unknown:
                        pays += assumption.allowedCost
                    }
                }
                lines.append(.init(service: service, visits: visits, costShare: text ?? "—", memberPays: rounded(pays)))
            }

            let medical = lines.reduce(Decimal(0)) { $0 + $1.memberPays }
            let outOfPocket: Decimal
            let reachedMax: Bool
            if let rxMax {
                let cappedMedical = outOfPocketMax.map { min(medical, $0) } ?? medical
                outOfPocket = cappedMedical + min(drugCost, rxMax)
                reachedMax = outOfPocketMax.map { medical >= $0 } ?? false || drugCost >= rxMax
            } else {
                let spent = medical + drugCost
                outOfPocket = outOfPocketMax.map { min(spent, $0) } ?? spent
                reachedMax = outOfPocketMax.map { spent >= $0 } ?? false
            }
            let credit = isHSA ? contribution : min(contribution, outOfPocket)
            scenarios[scenario] = .init(
                lines: lines,
                outOfPocket: rounded(outOfPocket),
                reachedOutOfPocketMax: reachedMax,
                total: rounded((premium ?? 0) + outOfPocket - credit)
            )
        }

        let worstCase: Decimal? = {
            guard let premium, let outOfPocketMax else { return nil }
            return rounded(premium + outOfPocketMax + (rxMax ?? 0) - (isHSA ? contribution : 0))
        }()

        return PlanCostEstimate(
            planKey: planKey,
            annualPremium: premium.map(rounded),
            deductible: deductible,
            outOfPocketMax: outOfPocketMax,
            prescriptionOutOfPocketMax: rxMax,
            accountType: accountType,
            accountContribution: contribution,
            scenarios: scenarios,
            worstCase: worstCase,
            notes: notes,
            drugLines: drugLines
        )
    }

    static func drugLine(
        for medication: ReportSnapshot.MedicationEntry,
        plan: CatalogPlan,
        findings: [MedicationFinding]
    ) -> PlanCostEstimate.DrugLine {
        // Drug tiers don't depend on the enrollment type.
        drugLine(for: medication, terms: plan.terms(for: .selfAndFamily), findings: findings)
    }

    static func drugLine(
        for medication: ReportSnapshot.MedicationEntry,
        terms: PlanTerms,
        findings: [MedicationFinding]
    ) -> PlanCostEstimate.DrugLine {
        let fills = max(0, medication.fillsPerYear ?? 12)
        let price = medication.pricePerFill
        func line(_ yearly: Decimal?, _ basis: String) -> PlanCostEstimate.DrugLine {
            .init(medication: medication.name, fillsPerYear: fills, memberPaysPerYear: yearly.map(rounded), basis: basis)
        }

        guard let finding = findings.first(where: { $0.medication.lowercased() == medication.name.lowercased() }) else {
            return line(nil, "Coverage not checked")
        }
        switch finding.covered {
        case .unknown:
            return line(nil, "Coverage unknown")
        case .no:
            guard let price else { return line(nil, "Not covered; add a price per fill to estimate") }
            return line(price * Decimal(fills), "Not covered: full price × \(fills) fills")
        case .yes:
            break
        }
        if let perFill = finding.memberCostPerFill {
            return line(perFill * Decimal(fills), "\(ReportComposer.money(perFill)) per fill (plan document) × \(fills)")
        }
        guard let tier = finding.tierNumber,
              let tierText = terms.drugTiers.first(where: { $0.tier == tier })?.description
        else { return line(nil, "Covered, but the tier wasn't found") }

        // Tier text looks like "Preferred Brand - 35% Coinsurance".
        let costText = tierText.components(separatedBy: " - ").last ?? tierText
        switch CostShare(opmText: costText) {
        case .copay(let amount):
            return line(amount * Decimal(fills), "Tier \(tier) copay \(ReportComposer.money(amount)) × \(fills) fills")
        case .copayAfterDeductible(let amount):
            return line(amount * Decimal(fills),
                        "Tier \(tier) copay \(ReportComposer.money(amount)) after the deductible × \(fills) fills (deductible not counted)")
        case .nothing:
            return line(0, "Tier \(tier): no cost")
        case .coinsurance(let rate):
            let percent = NSDecimalNumber(decimal: rate * 100).intValue
            guard let price else {
                return line(nil, "Tier \(tier): \(percent)% coinsurance; add a price per fill to estimate")
            }
            return line(price * rate * Decimal(fills),
                        "Tier \(tier): \(percent)% of \(ReportComposer.money(price)) × \(fills) fills")
        case .unknown:
            return line(nil, "Tier \(tier) cost not stated (\(tierText))")
        }
    }

    static func rounded(_ value: Decimal) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, 2, .plain)
        return result
    }
}
