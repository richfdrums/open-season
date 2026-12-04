import Foundation
import SwiftData
import Testing
@testable import OpenSeason

/// A catalog plan with just the fields the cost engine and report use.
func makePlan(
    key: String = "aa|high option",
    carrier: String = "Test Carrier",
    option: String = "High Option",
    biweekly: Decimal? = 100,
    benefits: [String: String] = [:],
    nationwide: Bool = true,
    brochure: String? = nil
) -> CatalogPlan {
    CatalogPlan(
        key: key, planCode: String(key.prefix(2)), optionName: option, carrierName: carrier,
        planName: "\(carrier) \(option)", networkType: "PPO", optionType: "Traditional",
        brochureNumber: brochure ?? "RI \(key)", brochureName: "", drugListIDs: "", phone: "",
        carrierURL: "https://example.com", sbcURL: "example.com/sbc",
        providerDirectoryURL: "www.example.com/providers", formularyURL: "https://example.com/drugs",
        enrollmentCodes: EnrollmentCodes(selfOnly: "AA1", selfPlusOne: "AA3", selfAndFamily: "AA2"),
        rates: biweekly.map {
            [PlanRate(rateType: "NP Active", enrollmentType: .selfAndFamily, frequency: .biweekly, employeePays: $0, governmentPays: 500)]
        } ?? [],
        inNetwork: benefits, outOfNetwork: [:],
        serviceArea: [ServiceAreaRule(nationwide: nationwide, state: "", statewide: false, countyName: "",
                                      countyFIPS: nil, countywide: false, zipCodes: [])]
    )
}

let copayBenefits: [String: String] = [
    "Annual deductible (Self & Family)": "None",
    "Annual out-of-pocket maximum (Self & Family)": "$10,000",
    "Annual Out-of-Pocket Maximum for Prescription (Self and Family)": "None",
    "Type of account": "Not Applicable",
    "Primary Care Office Visit": "$30 Copayment",
    "Specialist Office Visit": "$50 Copayment",
    "Professional Services (Mental Health and Substance Use Disorder)": "$30",
    "Urgent Care": "Member Pays Nothing",
    "Emergency Care": "$300 Copayment",
    "Tier 1": "Generic - $10 Copayment",
]

let hdhpBenefits: [String: String] = [
    "Annual deductible (Self & Family)": "$3,400",
    "Annual out-of-pocket maximum (Self & Family)": "$4,000",
    "Annual Out-of-Pocket Maximum for Prescription (Self and Family)": "$2,000",
    "Type of account": "Health Savings Account",
    "Medical account contribution (Self & Family)": "$1,500",
    "Primary Care Office Visit": "15% Coinsurance",
    "Specialist Office Visit": "15%",
    "Professional Services (Mental Health and Substance Use Disorder)": "15% Coinsurance",
    "Urgent Care": "15% Coinsurance",
    "Emergency Care": "15% Coinsurance",
]

/// Simple usage: 2 PCP, 1 specialist, nothing else. Visit cost $100 each.
func simpleUsage(lowPCP: Int = 1, expectedPCP: Int = 2, specialist: Int = 1, cost: Decimal = 100) -> UsageAssumptions {
    var usage = UsageAssumptions(services: [:])
    for service in CareService.allCases {
        usage[service] = .init(lowVisits: 0, expectedVisits: 0, allowedCost: cost)
    }
    usage[.primaryCare] = .init(lowVisits: lowPCP, expectedVisits: expectedPCP, allowedCost: cost)
    usage[.specialist] = .init(lowVisits: 0, expectedVisits: specialist, allowedCost: cost)
    return usage
}

// MARK: - Cost share parsing

struct CostShareTests {
    @Test(arguments: [
        ("$35 Copayment", CostShare.copay(35)),
        ("$35", .copay(35)),
        ("$1,250 Copayment", .copay(1250)),
        ("20% Coinsurance", .coinsurance(Decimal(string: "0.2")!)),
        ("15%", .coinsurance(Decimal(string: "0.15")!)),
        ("12.5% Coinsurance", .coinsurance(Decimal(string: "0.125")!)),
        ("Member Pays Nothing", .nothing),
        ("$0 Copayment", .nothing),
        ("0% Coinsurance", .nothing),
        ("Not Covered", .unknown("Not Covered")),
        ("", .unknown("")),
    ])
    func parses(_ text: String, _ expected: CostShare) {
        #expect(CostShare(opmText: text) == expected)
    }

    @Test func parsesAmounts() {
        #expect(CostShare.amount(opmText: "$17,000") == 17000)
        #expect(CostShare.amount(opmText: "None") == 0)
        #expect(CostShare.amount(opmText: "Not applicable") == nil)
        #expect(CostShare.amount(opmText: nil) == nil)
    }
}

// MARK: - Cost engine

struct CostEngineTests {
    @Test func copayPlan() throws {
        let plan = makePlan(benefits: copayBenefits)
        let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage())

        #expect(estimate.annualPremium == 2600)
        let expected = try #require(estimate.scenarios[.expected])
        #expect(expected.outOfPocket == 110) // 2 × $30 + 1 × $50
        #expect(expected.total == 2710)
        #expect(estimate.scenarios[.low]?.outOfPocket == 30)
        #expect(estimate.worstCase == 12600)
        #expect(estimate.notes.isEmpty)
    }

    @Test func coinsuranceAppliesDeductibleFirst() throws {
        var benefits = hdhpBenefits
        benefits["Type of account"] = "Not Applicable"
        let plan = makePlan(benefits: benefits)
        // 10 PCP visits at $500: the first 6.8 visits pay toward the $3,400 deductible.
        let usage = simpleUsage(expectedPCP: 10, specialist: 0, cost: 500)
        let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: usage)
        // $3,400 deductible + 15% of the remaining $1,600 = $3,640.
        #expect(estimate.scenarios[.expected]?.outOfPocket == 3640)
        #expect(estimate.scenarios[.expected]?.reachedOutOfPocketMax == false)
    }

    @Test func capsAtOutOfPocketMax() throws {
        var benefits = hdhpBenefits
        benefits["Type of account"] = "Not Applicable"
        let plan = makePlan(benefits: benefits)
        let usage = simpleUsage(expectedPCP: 40, specialist: 0, cost: 500)
        let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: usage)
        #expect(estimate.scenarios[.expected]?.outOfPocket == 4000)
        #expect(estimate.scenarios[.expected]?.reachedOutOfPocketMax == true)
    }

    @Test func hsaCountsAsMoneyBack() throws {
        let plan = makePlan(benefits: hdhpBenefits)
        let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage(expectedPCP: 0, specialist: 0))
        #expect(estimate.accountType == "Health Savings Account")
        #expect(estimate.accountContribution == 1500)
        // No care: premium $2,600 − HSA $1,500.
        #expect(estimate.scenarios[.expected]?.total == 1100)
        // Worst case: premium + medical max + separate Rx max − HSA.
        #expect(estimate.worstCase == Decimal(7100))
        #expect(estimate.prescriptionOutOfPocketMax == 2000)
    }

    @Test func hraOnlyOffsetsSpending() throws {
        var benefits = hdhpBenefits
        benefits["Type of account"] = "Health Reimbursement Arrangement"
        let plan = makePlan(benefits: benefits)
        let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage(expectedPCP: 2, specialist: 0))
        // $200 of care, all toward the deductible; the HRA covers it.
        #expect(estimate.scenarios[.expected]?.outOfPocket == 200)
        #expect(estimate.scenarios[.expected]?.total == 2600)
        #expect(estimate.worstCase == Decimal(8600))
    }

    @Test func missingDataIsReported() {
        var benefits = copayBenefits
        benefits["Specialist Office Visit"] = "Not Covered"
        benefits["Annual out-of-pocket maximum (Self & Family)"] = nil
        let plan = makePlan(biweekly: nil, benefits: benefits)
        let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: simpleUsage())
        #expect(estimate.annualPremium == nil)
        #expect(estimate.total(.expected) == nil)
        #expect(estimate.worstCase == nil)
        #expect(estimate.scenarios[.expected]?.outOfPocket == 160) // 2 × $30 + full $100 for the unreadable specialist visit
        #expect(estimate.notes.count == 3)
    }
}

// MARK: - Report

@MainActor
struct ReportTests {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws {
        container = try AppStore.makeContainer(inMemory: true)
    }

    func makeSnapshot(baseline: CatalogPlan?, others: [CatalogPlan]) throws -> ReportSnapshot {
        try DefaultDataSeeder.seedIfNeeded(in: context)
        let household = try #require(try context.fetch(FetchDescriptor<Household>()).first)
        household.usage = simpleUsage()
        let doctor = Doctor(name: "Dr. Pipe | Test", specialty: "Dermatology")
        context.insert(doctor)
        doctor.patients = try context.fetch(FetchDescriptor<FamilyMember>()).filter { $0.name == "Pat" }
        let catalog = PlanCatalog(
            planYear: 2027, plans: ([baseline].compactMap(\.self) + others),
            source: CatalogSource(origin: .bundled, fileNames: ["a.xlsx"], importedAt: .now), warnings: []
        )
        return ReportSnapshot.make(
            title: "Test Report",
            household: household,
            members: try context.fetch(FetchDescriptor<FamilyMember>()),
            doctors: try context.fetch(FetchDescriptor<Doctor>()),
            medications: try context.fetch(FetchDescriptor<Medication>()),
            baseline: baseline,
            comparisons: others,
            catalog: catalog,
            now: Date(timeIntervalSince1970: 1_796_000_000)
        )
    }

    @Test func snapshotOrdersBaselineFirstWithoutDuplicates() throws {
        let current = makePlan(key: "11|basic option", carrier: "Current", benefits: copayBenefits)
        let other = makePlan(key: "22|hdhp", carrier: "Other", biweekly: 50, benefits: hdhpBenefits)
        let snapshot = try makeSnapshot(baseline: current, others: [other, current])
        #expect(snapshot.plans.map(\.key) == ["11|basic option", "22|hdhp"])
        #expect(snapshot.estimates.count == 2)
        #expect(snapshot.family.map(\.name) == ["Dana", "Pat", "Riley", "Quinn"])
        #expect(snapshot.medications.first { $0.name == "Skyrizi" }?.takenBy == ["Pat"])
        #expect(snapshot.doctors.first?.patients == ["Pat"])
    }

    @Test func markdownHasAllSections() throws {
        let current = makePlan(key: "11|basic option", carrier: "Current", benefits: copayBenefits)
        let other = makePlan(key: "22|hdhp", carrier: "Other", biweekly: 50, benefits: hdhpBenefits)
        let markdown = ReportComposer.markdown(for: try makeSnapshot(baseline: current, others: [other]))

        for heading in ["# Test Report", "## Bottom line", "## At a glance", "## Key benefits (in-network)",
                        "## Expected-use costs by service", "### How the estimates work", "## Medications",
                        "## Doctors", "## Notes and sources"] {
            #expect(markdown.contains(heading), "missing \(heading)")
        }
        #expect(markdown.contains("Current — High Option ★ current"))
        #expect(markdown.contains("Dr. Pipe \\| Test"), "pipes in cells are escaped")
        #expect(markdown.contains("[Provider directory](https://www.example.com/providers)"))
        #expect(markdown.contains("Skyrizi"))
    }

    @Test func bottomLineComparesToCurrentPlan() throws {
        // Current: $2,600 premium + $110 copays = $2,710.
        // Other (HSA): $1,300 premium + $300 deductible spending − $1,500 HSA = $100.
        let current = makePlan(key: "11|basic option", carrier: "Current", benefits: copayBenefits)
        let other = makePlan(key: "22|hdhp", carrier: "Other", biweekly: 50, benefits: hdhpBenefits)
        let line = ReportComposer.bottomLine(try makeSnapshot(baseline: current, others: [other]))
        #expect(line.contains("**Lowest expected cost:** Other — High Option: $100 a year, **$2,610 less** than your current plan."))
        #expect(line.contains("**Lowest premium:** Other — High Option: $1,300 a year, **$1,300 less**"))
        // Other: $1,300 + $4,000 + $2,000 Rx − $1,500 HSA = $5,800; current: $2,600 + $10,000 = $12,600.
        #expect(line.contains("**Lowest worst case:** Other — High Option: $5,800, **$6,800 less** than your current plan."))
    }

    @Test func worksWithoutBaseline() throws {
        let other = makePlan(key: "22|hdhp", carrier: "Other", benefits: hdhpBenefits)
        let markdown = ReportComposer.markdown(for: try makeSnapshot(baseline: nil, others: [other]))
        #expect(markdown.contains("## At a glance"))
        #expect(!markdown.contains("vs. current plan"))
    }

    @Test func reportStoresSnapshot() throws {
        let current = makePlan(key: "11|basic option", carrier: "Current", benefits: copayBenefits)
        let snapshot = try makeSnapshot(baseline: current, others: [])
        let report = try ComparisonReport(snapshot: snapshot, markdown: "# hi")
        context.insert(report)
        try context.save()

        let saved = try #require(try context.fetch(FetchDescriptor<ComparisonReport>()).first)
        #expect(saved.title == "Test Report")
        #expect(saved.planKeys == ["11|basic option"])
        #expect(saved.snapshot?.estimates == snapshot.estimates)
        #expect(saved.snapshot?.plans == snapshot.plans)
    }

    @Test func usageDefaultsAndRoundTrip() throws {
        try DefaultDataSeeder.seedIfNeeded(in: context)
        let household = try #require(try context.fetch(FetchDescriptor<Household>()).first)
        #expect(household.usage == .defaults)
        var usage = household.usage
        usage[.specialist].expectedVisits = 20
        household.usage = usage
        #expect(household.usage[.specialist].expectedVisits == 20)
        #expect(household.usage[.primaryCare] == UsageAssumptions.defaults[.primaryCare])
    }
}

// MARK: - Real data and rendering

struct RealDataReportTests {
    @Test func fepBlueBasicExpectedCost() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let basic = try #require(catalog.plan(withKey: "11|basic option"))
        let estimate = CostEngine.estimate(plan: basic, enrollmentType: .selfAndFamily, usage: .defaults)
        // $387.54 × 26 = $10,076.04 premium.
        // Copays: 8 × $35 PCP + 8 × $50 specialist + 6 × $35 mental health + 2 × $50 urgent care = $990.
        #expect(estimate.annualPremium == Decimal(string: "10076.04"))
        #expect(estimate.scenarios[.expected]?.outOfPocket == 990)
        #expect(estimate.total(.expected) == Decimal(string: "11066.04"))
        #expect(estimate.worstCase == Decimal(string: "27076.04"))
        #expect(estimate.notes.isEmpty)
    }

    @Test func everyAvailablePlanEstimatesCleanly() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let location = CoverageLocation(zip: "22102", state: "VA", countyFIPS: 51059)
        let plans = catalog.plansAvailable(at: location)
        #expect(plans.count > 10)
        for plan in plans {
            let estimate = CostEngine.estimate(plan: plan, enrollmentType: .selfAndFamily, usage: .defaults)
            #expect(estimate.notes.isEmpty, "\(plan.displayName): \(estimate.notes)")
            #expect(estimate.total(.expected) != nil, "\(plan.displayName)")
        }
    }
}

struct MarkdownHTMLTests {
    @Test func scriptLiteralCannotCloseScriptTag() {
        let literal = MarkdownHTML.scriptStringLiteral("a </script><script>alert(1)</script> \"q\" \u{2028}")
        #expect(!literal.contains("</script>"))
        #expect(!literal.contains("<"))
        #expect(literal.hasPrefix("\"") && literal.hasSuffix("\""))
        #expect(literal.contains("\\u003c"))
        #expect(literal.contains("\\u2028"))
    }

    @Test func pageInlinesBundledScripts() {
        let page = MarkdownHTML.page(markdown: "# Hello")
        #expect(page.contains("Content-Security-Policy"))
        #expect(page.contains("marked v15.0.12"))
        #expect(page.contains("DOMPurify 3.2.6"))
        #expect(page.contains("--accent"))
        #expect(page.contains("\"# Hello\""))
    }
}

// MARK: - Rendering in a real web view

import WebKit

@MainActor
final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(_ html: String, in webView: WKWebView) async throws {
        webView.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

@MainActor
struct RenderedReportTests {
    @Test func reportRendersTablesAndSanitizesHTML() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let plans = ["11|basic option", "10|standard option", "13|fep blue focus"].compactMap { catalog.plan(withKey: $0) }
        #expect(plans.count == 3)
        let snapshot = ReportSnapshot(
            title: "Render Test", createdAt: .now, planYear: 2027, zipCode: "22102", stateCode: "VA",
            countyName: "Fairfax", enrollmentType: .selfAndFamily, family: [], doctors: [],
            medications: [.init(name: "Skyrizi", dosage: "", notes: "", takenBy: ["Pat"])],
            usage: .defaults, plans: plans, baselinePlanKey: plans[0].key,
            estimates: plans.map { CostEngine.estimate(plan: $0, enrollmentType: .selfAndFamily, usage: .defaults) },
            dataCitation: catalog.source.citation
        )
        let markdown = ReportComposer.markdown(for: snapshot) + "\n\n<script>window.injected = true</script><img src=x onerror=\"window.injected=true\">\n"

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        let waiter = NavigationWaiter()
        try await waiter.load(MarkdownHTML.page(markdown: markdown), in: webView)

        let tables = try await webView.evaluateJavaScript("document.querySelectorAll('.table-wrap table').length") as? Int
        let headings = try await webView.evaluateJavaScript("document.querySelectorAll('h2').length") as? Int
        let title = try await webView.evaluateJavaScript("document.querySelector('h1').textContent") as? String
        let injected = try await webView.evaluateJavaScript("window.injected === true") as? Bool
        let links = try await webView.evaluateJavaScript("document.querySelectorAll('a[href^=\"https://\"]').length") as? Int

        #expect(title == "Render Test")
        #expect((tables ?? 0) >= 5, "tables: \(String(describing: tables))")
        #expect((headings ?? 0) >= 7, "headings: \(String(describing: headings))")
        #expect((links ?? 0) >= 3)
        #expect(injected == false, "DOMPurify must strip scripts and event handlers")
    }
}
