import Foundation
import Testing
@testable import OpenSeason

struct MarketTests {
    @Test func fehbTermsComeFromOPMColumns() {
        let terms = makePlan(biweekly: 100, benefits: hdhpBenefits).terms(for: .selfAndFamily)
        #expect(terms.premiumPerPeriod == 100)
        #expect(terms.annualPremium == 2_600)
        #expect(terms.deductible == "$3,400")
        #expect(terms.outOfPocketMax == "$4,000")
        #expect(terms.prescriptionOutOfPocketMax == "$2,000")
        #expect(terms.accountType == "Health Savings Account")
        #expect(terms.accountContribution == "$1,500")
        #expect(terms.costShare[.primaryCare] == "15% Coinsurance")
        #expect(terms.costShare[.emergency] == "15% Coinsurance")

        let selfOnly = makePlan(biweekly: 100, benefits: copayBenefits).terms(for: .selfOnly)
        #expect(selfOnly.annualPremium == nil, "the test plan has only a Self & Family rate")
        #expect(selfOnly.missingPremiumNote == "No active-employee premium in OPM data for Self Only.")
        #expect(selfOnly.drugTiers == [PlanTerms.DrugTier(tier: 1, description: "Generic - $10 Copayment")])
    }

    @Test func costEngineWorksFromTermsAlone() {
        // A plan from a market with monthly premiums and no OPM data behind it.
        let terms = PlanTerms(
            premiumPerPeriod: 500, annualPremium: 6_000, missingPremiumNote: "",
            deductible: "$1,000", outOfPocketMax: "$8,000", prescriptionOutOfPocketMax: nil,
            accountType: nil, accountContribution: nil, preventiveCare: "No Charge", mailOrder: nil,
            costShare: [.primaryCare: "$25 Copayment", .specialist: "20% Coinsurance after deductible"],
            drugTiers: []
        )
        let estimate = CostEngine.estimate(planKey: "va|test", terms: terms, usage: simpleUsage())
        #expect(estimate.planKey == "va|test")
        #expect(estimate.annualPremium == 6_000)
        // Expected use: 2 primary care visits at $25 + 1 specialist visit, all deductible ($100).
        #expect(estimate.scenarios[.expected]?.outOfPocket == 150)
        #expect(estimate.total(.expected) == 6_150)
        #expect(estimate.worstCase == 14_000)
    }

    @Test func planEntryPointMatchesTermsEntryPoint() {
        let plan = makePlan(biweekly: 120, benefits: hdhpBenefits)
        let viaPlan = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage())
        let viaTerms = CostEngine.estimate(planKey: plan.key, terms: plan.terms(for: .selfAndFamily), usage: simpleUsage())
        #expect(viaPlan == viaTerms)
    }

    @Test func reportsSavedBeforeMarketsAreFEHB() throws {
        var snapshot = ReportWriterTests().snapshot()
        snapshot.market = nil
        let data = try JSONEncoder().encode(snapshot)
        #expect(String(decoding: data, as: UTF8.self).contains("\"market\"") == false)
        let decoded = try JSONDecoder().decode(ReportSnapshot.self, from: data)
        #expect(decoded.market == nil)
        #expect(decoded.resolvedMarket == .fehb)
    }

    @Test @MainActor func householdsDefaultToFEHB() {
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "")
        #expect(household.market == .fehb)
        #expect(household.marketRaw == "fehb")
    }

    @Test func promptsUseTheMarketsWording() {
        #expect(LookupPrompts.system(for: .fehb).contains("You research US Federal Employees Health Benefits (FEHB) plans"))
        #expect(ReportWriter.system(for: .fehb).contains("choose a US federal (FEHB) health plan"))
        let chat = ReportChat.request(report: "r", messages: [], sessionID: nil, market: .fehb).system
        #expect(chat.contains("US federal (FEHB) health plan comparison report"))
        #expect(chat.contains("well-established FEHB rules"))
        #expect(chat.contains("the plan's brochure, drug list"))
    }
}
