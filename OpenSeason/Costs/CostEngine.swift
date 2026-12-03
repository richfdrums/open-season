import Foundation

/// Yearly cost estimate for one plan. Medical services only: prescription drug
/// costs come from AI lookups (build step 4).
struct PlanCostEstimate: Codable, Sendable, Hashable {
    struct ServiceLine: Codable, Sendable, Hashable {
        let service: CareService
        let visits: Int
        let costShare: String
        let memberPays: Decimal
    }

    struct ScenarioCost: Codable, Sendable, Hashable {
        let lines: [ServiceLine]
        /// Out-of-pocket for medical services, after the deductible and the out-of-pocket cap.
        let outOfPocket: Decimal
        let reachedOutOfPocketMax: Bool
        /// Premium + out-of-pocket − account credit.
        let total: Decimal
    }

    let planKey: String
    /// Nil if OPM has no active-employee rate for this enrollment type.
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

    func total(_ scenario: UsageScenario) -> Decimal? {
        annualPremium == nil ? nil : scenarios[scenario]?.total
    }
}

/// Deterministic cost model. The rules are simple on purpose, and the report states them.
///
/// - Copays: the member pays the copay; the deductible does not apply.
/// - Coinsurance: the member pays the full allowed cost until the deductible is met,
///   then the coinsurance percentage.
/// - Out-of-pocket spending is capped at the plan's out-of-pocket maximum.
/// - HSA contributions count as money back. HRA contributions can only pay
///   out-of-pocket costs, so they offset at most what was spent.
enum CostEngine {
    static func estimate(
        plan: CatalogPlan,
        enrollmentType: EnrollmentType,
        usage: UsageAssumptions
    ) -> PlanCostEstimate {
        let benefits = plan.benefits
        var notes: [String] = []

        let premium = plan.annualEmployeePremium(for: enrollmentType)
        if premium == nil { notes.append("No active-employee premium in OPM data for \(enrollmentType.displayName).") }

        let deductible = CostShare.amount(opmText: benefits.deductible(for: enrollmentType)) ?? 0
        let outOfPocketMax = CostShare.amount(opmText: benefits.outOfPocketMaximum(for: enrollmentType))
        if outOfPocketMax == nil { notes.append("Out-of-pocket maximum not found; costs are not capped.") }
        let rxMax = CostShare.amount(opmText: benefits.prescriptionOutOfPocketMaximum(for: enrollmentType))
            .flatMap { $0 > 0 ? $0 : nil }

        let accountType = benefits.accountType.flatMap { $0.lowercased().contains("not applicable") ? nil : $0 }
        let contribution = accountType == nil
            ? 0
            : CostShare.amount(opmText: benefits["Medical account contribution (\(KeyBenefits.label(enrollmentType)))"]) ?? 0
        let isHSA = accountType?.lowercased().contains("savings") ?? false

        var scenarios: [UsageScenario: PlanCostEstimate.ScenarioCost] = [:]
        for scenario in UsageScenario.allCases {
            var deductibleLeft = deductible
            var lines: [PlanCostEstimate.ServiceLine] = []
            for service in CareService.allCases {
                let assumption = usage[service]
                let visits = assumption.visits(scenario)
                let text = benefits[service.benefitColumn]
                let share = CostShare(opmText: text)
                if case .unknown(let raw) = share, visits > 0 {
                    notes.append("\(service.displayName): couldn't read \"\(raw)\"; counted the full visit cost.")
                }
                var pays: Decimal = 0
                for _ in 0..<visits {
                    switch share {
                    case .copay(let amount):
                        pays += amount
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

            let spent = lines.reduce(Decimal(0)) { $0 + $1.memberPays }
            let capped = outOfPocketMax.map { min(spent, $0) } ?? spent
            let credit = isHSA ? contribution : min(contribution, capped)
            scenarios[scenario] = .init(
                lines: lines,
                outOfPocket: capped,
                reachedOutOfPocketMax: outOfPocketMax.map { spent >= $0 } ?? false,
                total: rounded((premium ?? 0) + capped - credit)
            )
        }

        let worstCase: Decimal? = {
            guard let premium, let outOfPocketMax else { return nil }
            return rounded(premium + outOfPocketMax + (rxMax ?? 0) - (isHSA ? contribution : 0))
        }()

        return PlanCostEstimate(
            planKey: plan.key,
            annualPremium: premium.map(rounded),
            deductible: deductible,
            outOfPocketMax: outOfPocketMax,
            prescriptionOutOfPocketMax: rxMax,
            accountType: accountType,
            accountContribution: contribution,
            scenarios: scenarios,
            worstCase: worstCase,
            notes: notes
        )
    }

    static func rounded(_ value: Decimal) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, 2, .plain)
        return result
    }
}
