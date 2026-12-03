import Foundation
import SwiftData
import Testing
@testable import OpenSeason

func med(_ name: String, fills: Int? = 12, price: Decimal? = nil) -> ReportSnapshot.MedicationEntry {
    ReportSnapshot.MedicationEntry(name: name, dosage: "", notes: "", takenBy: ["Pat"], fillsPerYear: fills, pricePerFill: price)
}

func finding(_ name: String, covered: TriState = .yes, tier: Int? = nil, perFill: Decimal? = nil,
             confidence: Confidence = .verified) -> MedicationFinding {
    var finding = MedicationFinding.notFound(name, note: "")
    finding.placeholder = nil // a real, recorded finding
    finding.covered = covered
    finding.tierNumber = tier
    finding.tier = tier.map { "Tier \($0)" }
    finding.memberCostPerFill = perFill
    finding.confidence = confidence
    return finding
}

let tieredBenefits: [String: String] = copayBenefits.merging([
    "Tier 1": "Generic - $10 Copayment",
    "Tier 2": "Preferred Brand - 35% Coinsurance",
    "Tier 3": "Non-Preferred Brand - Not applicable",
]) { _, new in new }

// MARK: - Drug costs

struct DrugCostTests {
    let plan = makePlan(benefits: tieredBenefits)

    func line(_ medication: ReportSnapshot.MedicationEntry, _ found: [MedicationFinding]) -> PlanCostEstimate.DrugLine {
        CostEngine.drugLine(for: medication, plan: plan, findings: found)
    }

    @Test func copayTier() {
        let result = line(med("Methylphenidate"), [finding("methylphenidate", tier: 1)])
        #expect(result.memberPaysPerYear == 120)
        #expect(result.basis.contains("Tier 1 copay $10 × 12"))
    }

    @Test func coinsuranceNeedsPrice() {
        #expect(line(med("Wegovy"), [finding("Wegovy", tier: 2)]).memberPaysPerYear == nil)
        let priced = line(med("Wegovy", price: 1000), [finding("Wegovy", tier: 2)])
        #expect(priced.memberPaysPerYear == 4200) // 35% × $1,000 × 12
        #expect(priced.basis.contains("35%"))
    }

    @Test func statedCostPerFillWins() {
        let result = line(med("Skyrizi", fills: 4, price: 20000), [finding("Skyrizi", tier: 2, perFill: 350)])
        #expect(result.memberPaysPerYear == 1400)
        #expect(result.basis.contains("plan document"))
    }

    @Test func notCoveredAndUnknown() {
        #expect(line(med("Wegovy", price: 1000), [finding("Wegovy", covered: .no)]).memberPaysPerYear == 12000)
        #expect(line(med("Wegovy"), [finding("Wegovy", covered: .no)]).memberPaysPerYear == nil)
        #expect(line(med("Wegovy"), [finding("Wegovy", covered: .unknown)]).basis == "Coverage unknown")
        #expect(line(med("Wegovy"), []).basis == "Coverage not checked")
        #expect(line(med("Wegovy"), [finding("Wegovy", tier: 3)]).basis.contains("not stated"))
        #expect(line(med("Wegovy"), [finding("Wegovy", tier: nil)]).basis.contains("tier wasn't found"))
    }

    @Test func drugsCountTowardTotalsAndSharedCap() {
        // Copay plan: OOP max $10,000, no separate Rx max.
        let estimate = CostEngine.estimate(
            plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage(),
            medications: [med("Methylphenidate"), med("Skyrizi", fills: 4, price: 30000)],
            findings: [finding("Methylphenidate", tier: 1), finding("Skyrizi", tier: 2)]
        )
        // Medical $110 + methylphenidate $120 + Skyrizi 35% × $30,000 × 4 = $42,000 → capped at $10,000.
        #expect(estimate.knownDrugCost == 42120)
        #expect(estimate.scenarios[.expected]?.outOfPocket == 10000)
        #expect(estimate.scenarios[.expected]?.reachedOutOfPocketMax == true)
        #expect(estimate.total(.expected) == 12600)
        #expect(estimate.unpricedDrugs.isEmpty)
    }

    @Test func separateRxMaxCapsDrugsOnly() {
        var benefits = hdhpBenefits
        benefits["Type of account"] = "Not Applicable"
        benefits["Tier 2"] = "Preferred Brand - 50% Coinsurance"
        let plan = makePlan(benefits: benefits)
        let estimate = CostEngine.estimate(
            plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage(expectedPCP: 0, specialist: 0),
            medications: [med("Wegovy", price: 1000)], findings: [finding("Wegovy", tier: 2)]
        )
        // $6,000 of drug spending, capped at the $2,000 Rx maximum.
        #expect(estimate.knownDrugCost == 6000)
        #expect(estimate.scenarios[.expected]?.outOfPocket == 2000)
    }
}

// MARK: - Overrides and the report

@MainActor
struct LookupReportTests {
    let current = makePlan(key: "11|basic option", carrier: "Current", benefits: tieredBenefits)
    let other = makePlan(key: "22|hdhp", carrier: "Other", biweekly: 50, benefits: hdhpBenefits)

    func snapshot() -> ReportSnapshot {
        ReportSnapshot(
            title: "Lookup Report", createdAt: Date(timeIntervalSince1970: 1_796_000_000), planYear: 2027,
            zipCode: "22102", stateCode: "VA", countyName: "Fairfax", enrollmentType: .selfAndFamily, family: [],
            doctors: [.init(name: "Dr. Ana Lee", specialty: "Dermatology", practice: "", location: "", patients: ["Pat"])],
            medications: [med("Methylphenidate"), med("Wegovy")],
            usage: simpleUsage(), plans: [current, other], baselinePlanKey: current.key, estimates: [],
            dataCitation: "Source: test"
        )
    }

    func run() -> LookupRun {
        var methylphenidate = finding("Methylphenidate", tier: 1)
        methylphenidate.sourceURL = "https://current.test/rx.pdf"
        methylphenidate.sourceQuote = "METHYLPHENIDATE ER Tier 1"
        var doctor = DoctorFinding.notFound("Dr. Ana Lee", note: "Directory is a search app.", checkURL: "https://current.test/find")
        doctor.confidence = .unknown
        let result = PlanLookupResult(
            planKey: current.key, planName: current.displayName,
            medications: [methylphenidate, finding("Wegovy", covered: .no, confidence: .likely)],
            doctors: [doctor], model: "scripted", usage: LLMUsage(inputTokens: 1000, outputTokens: 100), turns: 6,
            startedAt: .now, finishedAt: .now, error: nil, log: []
        )
        return LookupRun(provider: "Test · model", startedAt: .now, finishedAt: .now, results: [result], problems: [])
    }

    @Test func overridesWinOverFindings() {
        let overrides = [OverrideValue(planKey: current.key, kind: .doctor, itemName: "dr. ana lee", status: .yes, note: "Called the office")]
        let resolved = ResolvedFindings.resolve(plan: current, snapshot: snapshot(), run: run(), overrides: overrides)
        #expect(resolved.doctors.first?.inNetwork == .yes)
        #expect(resolved.doctors.first?.userConfirmed == true)
        #expect(resolved.doctors.first?.userNote == "Called the office")
        #expect(resolved.medications.first?.userConfirmed == nil)

        let unchecked = ResolvedFindings.resolve(plan: other, snapshot: snapshot(), run: run(), overrides: overrides)
        #expect(unchecked.doctors.first?.inNetwork == .unknown)
        #expect(unchecked.medications.first?.notes == "Not checked for this plan.")
    }

    @Test func reportShowsFindingsSourcesAndDrugCosts() {
        let overrides = [OverrideValue(planKey: current.key, kind: .doctor, itemName: "Dr. Ana Lee", status: .yes, note: "")]
        let markdown = ReportComposer.markdown(for: snapshot(), lookups: run(), overrides: overrides)

        #expect(markdown.contains("checked by AI (Test · model"))
        #expect(markdown.contains("### Coverage"))
        #expect(markdown.contains("✅ Covered · Tier 1 · _verified_"))
        #expect(markdown.contains("❌ Not covered · _likely_"))
        #expect(markdown.contains("✅ In network · **you confirmed**"))
        #expect(markdown.contains("[Source](https://current.test/rx.pdf)"))
        #expect(markdown.contains("Quote: “METHYLPHENIDATE ER Tier 1”"))
        #expect(markdown.contains("**$120**<br>Tier 1 copay $10 × 12 fills"))
        #expect(markdown.contains("| Drug costs, year | $120 + 1 not estimated |"))
        #expect(markdown.contains("Doctors in network | 1 of 1 |"))
        #expect(markdown.contains("## About the AI lookups"))
        #expect(markdown.contains("1,000 in, 100 out"))
        #expect(markdown.contains("**Not in the totals:**"))
    }

    @Test func reportWithoutLookupsKeepsChecklist() {
        let markdown = ReportComposer.markdown(for: snapshot())
        #expect(markdown.contains("**not checked yet**"))
        #expect(!markdown.contains("### Coverage"))
        #expect(!markdown.contains("## About the AI lookups"))
    }

    @Test func overridesAloneShowFindingTables() {
        let overrides = [OverrideValue(planKey: other.key, kind: .medication, itemName: "Wegovy", status: .yes, note: "")]
        let markdown = ReportComposer.markdown(for: snapshot(), overrides: overrides)
        #expect(markdown.contains("### Coverage"))
        #expect(markdown.contains("✅ Covered · **you confirmed**"))
    }

    @Test func reportsSavedBeforeLookupsStillLoad() throws {
        // A snapshot JSON without the newer optional fields (fillsPerYear, pricePerFill, drugLines).
        var json = try JSONValue.parse(JSONEncoder().encode(snapshot()))
        guard case .object(var object) = json else { Issue.record("not an object"); return }
        object["medications"] = [["name": "Wegovy", "dosage": "", "notes": "", "takenBy": ["Pat"]]]
        json = .object(object)
        let decoded = try JSONDecoder().decode(ReportSnapshot.self, from: json.jsonData())
        #expect(decoded.medications.first?.fillsPerYear == nil)
        #expect(ReportComposer.markdown(for: decoded).contains("Wegovy"))
    }

    @Test func reportStoresLookupRun() throws {
        let container = try AppStore.makeContainer(inMemory: true)
        let report = try ComparisonReport(snapshot: snapshot(), markdown: "")
        container.mainContext.insert(report)
        #expect(report.lookupRun == nil)
        report.lookupRun = run()
        try container.mainContext.save()
        let saved = try #require(try container.mainContext.fetch(FetchDescriptor<ComparisonReport>()).first)
        #expect(saved.lookupRun?.results.first?.medications.count == 2)
        #expect(saved.lookupRun?.usage.inputTokens == 1000)
    }

    @Test func overrideModelRoundTrips() throws {
        let container = try AppStore.makeContainer(inMemory: true)
        container.mainContext.insert(FindingOverride(planKey: "11|basic option", kind: .doctor, itemName: "Dr. X", status: .no, note: "n"))
        try container.mainContext.save()
        let saved = try #require(try container.mainContext.fetch(FetchDescriptor<FindingOverride>()).first)
        #expect(saved.value == OverrideValue(planKey: "11|basic option", kind: .doctor, itemName: "Dr. X", status: .no, note: "n"))
    }
}

struct TriStateParsingTests {
    @Test func parsesModelOutput() {
        #expect(TriState("yes") == .yes)
        #expect(TriState(.bool(false)) == .no)
        #expect(TriState("In-Network") == .yes)
        #expect(TriState("maybe") == .unknown)
        #expect(TriState(nil) == .unknown)
        #expect(Confidence("VERIFIED") == .verified)
        #expect(Confidence("confirmed") == .unknown, "the model can't claim the family's confirmation")
    }
}
