import Foundation
import SwiftData
import Testing
@testable import OpenSeason

// Fixtures are real marketplace replies for a fictional household (ZIP 22102, three people, $90,000),
// trimmed, with the doctor record replaced by a made-up one.
private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)"))
}

private let testDoctorID = "aaaaaaaa-0000-4000-8000-000000000001"

private func sampleRequest(providers: [MarketplaceRequest.Provider]? = nil) -> MarketplaceRequest {
    MarketplaceRequest(
        zipCode: "22102", countyFIPS: "51059", countyName: "Fairfax", coverageYear: 2027, householdIncome: 90_000,
        members: [.init(relationship: .primary, birthYear: 1981), .init(relationship: .spouse, birthYear: 1983),
                  .init(relationship: .child, birthYear: 2016)],
        providers: providers ?? [.init(id: testDoctorID, record: ["providerId_placeholder": .string(testDoctorID)])]
    )
}

private let quotedAt = Date(timeIntervalSince1970: 1_796_000_000)

private func samplePlans() throws -> [CatalogPlan] {
    let list = try JSONValue.parse(fixture("virginia-plans.json"))["data"]?.arrayValue ?? []
    return MarketplaceParser.plans(from: list, request: sampleRequest(), quotedAt: quotedAt)
}

private func virginiaSnapshot() throws -> ReportSnapshot {
    let plans = try samplePlans()
    let usage = simpleUsage()
    return ReportSnapshot(
        title: "Virginia Report", createdAt: quotedAt, planYear: 2027, zipCode: "22102", stateCode: "VA",
        countyName: "Fairfax", enrollmentType: .selfAndFamily,
        family: [.init(name: "Dana", relationship: .planHolder, age: 45), .init(name: "Pat", relationship: .spouse, age: 43),
                 .init(name: "Quinn", relationship: .child, age: 10)],
        doctors: [.init(name: "Dr. Jane Testdoctor", specialty: "Primary care", practice: "", location: "",
                        patients: ["Pat"], marketplaceProviderID: testDoctorID),
                  .init(name: "Dr. Ana Lee", specialty: "Dermatology", practice: "", location: "", patients: ["Quinn"])],
        medications: [.init(name: "Metformin", dosage: "", notes: "", takenBy: ["Dana"])],
        usage: usage, plans: [plans[0], plans[1]], baselinePlanKey: "",
        estimates: [plans[0], plans[1]].map { CostEngine.estimate(plan: $0, enrollmentType: .selfAndFamily, usage: usage) },
        dataCitation: CatalogSource(origin: .marketplace, fileNames: [], importedAt: quotedAt).citation,
        market: .virginia
    )
}

struct VirginiaPlanParsingTests {
    @Test func plansCarryTheHouseholdsQuote() throws {
        let plans = try samplePlans()
        #expect(plans.count == 4)
        let anthem = plans[0]
        #expect(anthem.key == "va|88380VA0990018-01")
        #expect(anthem.market == .virginia)
        #expect(anthem.displayName == "Anthem HealthKeepers Bronze X DED 5500 HSA")
        #expect(anthem.carrierName == "HealthKeepers")
        #expect(anthem.kindDescription == "HMO · Bronze · HSA-eligible")

        let quote = try #require(anthem.marketplace)
        #expect(quote.monthlyPremiumBeforeSavings == Decimal(string: "1211.05"))
        #expect(quote.monthlySavings == 748)
        #expect(quote.monthlyPremium == Decimal(string: "463.05"))
        #expect(quote.members.map(\.age) == [45, 43, 10])

        let terms = anthem.terms(for: .selfOnly)
        #expect(terms.premiumPerPeriod == Decimal(string: "463.05"))
        #expect(terms.annualPremium == Decimal(string: "5556.6"))
        #expect(terms.deductible == "$11,000 family ($5,500 per person)")
        #expect(terms.outOfPocketMax == "$22,000 family ($11,000 per person)")
        #expect(terms.costShare[.primaryCare] == "$30 Copay")
        #expect(terms.drugTiers.first == PlanTerms.DrugTier(tier: 1, description: "Generic - 35% Coinsurance after deductible"))
        #expect(terms.accountType == nil, "HSA-eligible plans come with no deposit")
    }

    @Test func separateDrugDeductibleAndCarrierPrefix() throws {
        let plans = try samplePlans()
        let kaiser = plans[1].terms(for: .selfAndFamily)
        #expect(kaiser.deductible == "$0 family ($0 per person)")
        #expect(kaiser.prescriptionDeductible == "$500 per person")
        #expect(plans[2].displayName == "Oscar — Bronze Classic Standard", "names that start with a metal level get the carrier")
        #expect(plans[0].networkGroup != plans[1].networkGroup)
    }

    @Test func doctorNetworkStatusPerPlan() throws {
        let plans = try samplePlans()
        let inNetwork = try #require(plans[0].marketplace?.provider(testDoctorID))
        #expect(inNetwork.status == .yes)
        #expect(inNetwork.name == "Dr. Jane Q Testdoctor")
        #expect(inNetwork.inNetworkAddresses == ["100 Example St Ste 1, Vienna"])
        #expect(inNetwork.addressCount == 2)
        #expect(plans[1].marketplace?.provider(testDoctorID)?.status == TriState.no)
    }

    @Test func plansAreAvailableWhereTheyWereQuoted() throws {
        let plan = try samplePlans()[0]
        #expect(plan.isAvailable(at: CoverageLocation(zip: "22102", state: "VA", countyFIPS: 51059)))
        #expect(!plan.isAvailable(at: CoverageLocation(zip: "23220", state: "VA", countyFIPS: 51760)))
    }

    @Test func savingsCountiesAndDoctorSearch() throws {
        let savings = MarketplaceParser.savings(from: try JSONValue.parse(fixture("virginia-savings.json")))
        #expect(savings.monthlyTaxCredit == 748)
        #expect(savings.benchmarkPremium == 1515)
        #expect(savings.benchmarkPremiumAfterCredit == 767)
        #expect(savings.memberEligibility == ["APTC", "APTC", "APTC"])
        #expect(savings.otherCoverageNotes.isEmpty)

        let counties = MarketplaceParser.counties(from: [
            "Fairfax": ["countyCode": "51059", "stateCode": "VA"],
            "Montgomery": ["countyCode": "24031", "stateCode": "MD"],
        ])
        #expect(counties == [MarketplaceCounty(fips: 51059, name: "Fairfax")])

        let doctors = MarketplaceParser.doctorSearch(from: try JSONValue.parse(fixture("virginia-doctor-search.json")))
        #expect(doctors.map(\.name) == ["John Testdoctor", "Dr. Jane Q Testdoctor"], "closest first")
        #expect(doctors[1].summary == "Dr. Jane Q Testdoctor · Family Medicine · 100 Example St Ste 1, Vienna")
        #expect(doctors[1].specialties == ["Family Medicine", "Internal Medicine"])
    }
}

struct MarketplaceCostTests {
    @Test(arguments: [
        ("No Charge", CostShare.nothing),
        ("No Charge after deductible", .copayAfterDeductible(0)),
        ("$50 Copay after deductible", .copayAfterDeductible(50)),
        ("$30 Copay", .copay(30)),
        ("35% Coinsurance after deductible", .coinsurance(Decimal(string: "0.35")!)),
        ("First 5 visits at no charge, then $10 Copay", .copay(10)),
        ("First 3 visits at $55 Copay, 35% Coinsurance after deductible", .coinsurance(Decimal(string: "0.35")!)),
    ])
    func parsesMarketplaceWording(text: String, expected: CostShare) {
        #expect(CostShare(opmText: text) == expected)
    }

    @Test func copayAfterDeductibleCountsTheDeductibleFirst() {
        let terms = PlanTerms(
            premiumPerPeriod: 100, annualPremium: 1_200, missingPremiumNote: "", deductible: "$1,000",
            outOfPocketMax: "$9,000", prescriptionOutOfPocketMax: nil, accountType: nil, accountContribution: nil,
            preventiveCare: nil, mailOrder: nil, costShare: [.primaryCare: "$50 Copay after deductible"], drugTiers: []
        )
        let estimate = CostEngine.estimate(planKey: "va|t", terms: terms, usage: simpleUsage(expectedPCP: 3, specialist: 0, cost: 400))
        // $400 + $400 go to the deductible; the third visit pays the last $200 of it, then the $50 copay.
        #expect(estimate.scenarios[.expected]?.outOfPocket == 1_050)
    }
}

@MainActor
struct MarketplaceRequestTests {
    @Test func buildsFromSettingsWithoutNames() throws {
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "")
        household.market = .virginia
        household.countyFIPS = 51059
        household.countyName = "Fairfax"
        household.annualIncome = 90_000
        let members = [
            FamilyMember(name: "Pat", relationship: .spouse, birthYear: 1983, sortOrder: 0),
            FamilyMember(name: "Dana", relationship: .planHolder, birthYear: 1981, sortOrder: 1),
            FamilyMember(name: "Quinn", relationship: .child, birthYear: 2016, sortOrder: 2),
            FamilyMember(name: "Sam", relationship: .other, birthYear: 2010, sortOrder: 3),
        ]
        let matched = Doctor(name: "Dr. Jane Testdoctor", specialty: "Primary care")
        let doctors = MarketplaceParser.doctorSearch(from: try JSONValue.parse(fixture("virginia-doctor-search.json")))
        matched.setMarketplaceProvider(doctors[1])
        let unmatched = Doctor(name: "Dr. Ana Lee", specialty: "Dermatology")

        let request = try MarketplaceRequest.make(household: household, members: members, doctors: [matched, unmatched])
        #expect(request.members.map(\.relationship) == [.primary, .spouse, .child, .child])
        #expect(request.members.map(\.dateOfBirth) == ["07/01/1981", "07/01/1983", "07/01/2016", "07/01/2010"])
        #expect(request.members.map { $0.ageAtCoverageStart(2027) } == [45, 43, 10, 16])
        #expect(request.providers.map(\.id) == [testDoctorID])
        #expect(request.householdDescription == "4 people (ages 45, 43, 10, and 16)")

        let sent = VirginiaMarketplaceClient().savingsBody(request).jsonString
        for name in ["Pat", "Dana", "Quinn", "Sam"] {
            #expect(!sent.contains(name), "\(name) was sent to the marketplace")
        }
        #expect(sent.contains("\"householdIncome\":\"90000\""))

        household.annualIncome = 0
        #expect(throws: MarketplaceError.self) {
            try MarketplaceRequest.make(household: household, members: members, doctors: [])
        }
    }

    @Test func fingerprintChangesWithTheHousehold() {
        let base = sampleRequest()
        let richer = MarketplaceRequest(zipCode: base.zipCode, countyFIPS: base.countyFIPS, countyName: base.countyName,
                                        coverageYear: base.coverageYear, householdIncome: 120_000, members: base.members,
                                        providers: base.providers)
        #expect(base.fingerprint == sampleRequest().fingerprint)
        #expect(base.fingerprint != richer.fingerprint)
        #expect(base.fingerprint != sampleRequest(providers: []).fingerprint)
    }
}

/// Queues the marketplace's replies for one full quote.
private func enqueueQuote(host: String) throws {
    let preferences = """
    {"success":true,"data":{"pdPreferences":{"medicalUse":"LEVEL2","prescriptionUse":"LEVEL2","benefits":[],"providers":[],
    "prescriptions":[],"pdHouseholdId":6766838,"eligLeadId":3079847,"medicalCondition":null,"medicalProcedure":null,
    "zipCode":"22102","coverageYear":"2027","providerSearchAPI":"inhouse"}}}
    """
    MockURLProtocol.enqueue(host: host, [
        .init(status: 200, body: "<html></html>"),
        .init(status: 200, body: #"{"csrfToken":"tok-1","coverageYear":"2027"}"#),
        .init(status: 200, body: String(decoding: try fixture("virginia-savings.json"), as: UTF8.self)),
        .init(status: 200, body: #"{"success":true,"errorMessage":null,"shoppingId":"sid-1"}"#),
        .init(status: 200, body: "<html></html>"),
        .init(status: 200, body: "{}"),
        .init(status: 200, body: preferences),
        .init(status: 201, body: #"{"success":true,"status":"success"}"#),
        .init(status: 200, body: "{}"),
        .init(status: 200, body: String(decoding: try fixture("virginia-plans.json"), as: UTF8.self)),
    ])
}

private func mockClient(host: String) -> VirginiaMarketplaceClient {
    var client = VirginiaMarketplaceClient()
    client.baseURL = URL(string: "https://\(host)")!
    client.makeSession = { MockURLProtocol.session() }
    client.networkRetryDelays = [0]
    return client
}

struct VirginiaMarketplaceClientTests {
    @Test func runsTheGuestShoppingFlow() async throws {
        let host = uniqueHost()
        try enqueueQuote(host: host)
        let quote = try await mockClient(host: host).quote(sampleRequest(), now: quotedAt)
        #expect(quote.plans.count == 4)
        #expect(quote.savings.monthlyTaxCredit == 748)

        let requests = MockURLProtocol.requests(host: host)
        #expect(requests.count == 10)
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "OpenSeason/1.0 (macOS)" })

        let savings = requests[2]
        #expect(savings.url?.path() == "/hix/calculateSavings")
        #expect(savings.value(forHTTPHeaderField: "csrftoken") == "tok-1")
        let sent = try body(of: savings)
        #expect(sent["members"]?[0]?["relationshipToPrimary"] == "SELF")
        #expect(sent["members"]?[2]?["dateOfBirth"] == "07/01/2016")
        #expect(sent["countyCode"] == "51059")

        #expect(requests[3].url?.absoluteString.contains("leadId=TEST-LEAD%2BID/1&coverageYear=2027") == true)

        let saved = try body(of: requests[7])
        #expect(requests[7].url?.path() == "/plandisplay-api/plandisplay/savePreferences")
        #expect(requests[7].value(forHTTPHeaderField: "x-auth-type") == "keycloak")
        #expect(saved["householdId"] == 6766838)
        #expect(saved["preferencesData"]?["providers"]?[0]?["providerId_placeholder"] == .string(testDoctorID))
        #expect(saved["preferencesData"]?["providers"]?[0]?["bucket"] == "published")
        #expect(saved["preferencesData"]?["providerSearchAPI"] == nil, "only the fields the site sends back")

        let listing = try body(of: requests[9])
        #expect(listing["shoppingId"] == "sid-1")
    }

    @Test func reportsAFailedSavingsEstimate() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [
            .init(status: 200, body: "<html></html>"),
            .init(status: 200, body: #"{"csrfToken":"tok-1"}"#),
            .init(status: 200, body: #"{"status":"failure","message":"Invalid county"}"#),
        ])
        await #expect(throws: MarketplaceError.unexpected("couldn't estimate savings (Invalid county).")) {
            _ = try await mockClient(host: host).quote(sampleRequest())
        }
    }

    @Test @MainActor func storeSavesAndReloadsTheQuote() async throws {
        let host = uniqueHost()
        try enqueueQuote(host: host)
        let directory = URL.temporaryDirectory.appending(path: "OpenSeasonTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CatalogStore(directory: directory)
        store.marketplaceClient = mockClient(host: host)
        await store.fetchMarketplacePlans(sampleRequest())
        #expect(store.marketplaceStatus == .idle)
        #expect(store.catalog(for: .virginia)?.plans.count == 4)
        #expect(store.catalog(for: .virginia)?.marketplace?.request == sampleRequest())

        let reopened = CatalogStore(directory: directory)
        #expect(reopened.catalog(for: .virginia) == nil)
        let cached = try #require(CatalogStore.readCache(at: reopened.marketplaceCacheURL))
        #expect(cached.plans.map(\.key) == store.marketplaceCatalog?.plans.map(\.key))
        #expect(cached.source.citation.hasPrefix("Source: Virginia's Insurance Marketplace"))
    }
}

struct VirginiaReportTests {
    @Test func marketplaceDoctorAnswersBeatAIAndLoseToTheFamily() throws {
        let snapshot = try virginiaSnapshot()
        let (anthem, kaiser) = (snapshot.plans[0], snapshot.plans[1])

        let onAnthem = ResolvedFindings.resolve(plan: anthem, snapshot: snapshot, run: nil, overrides: []).doctors
        #expect(onAnthem[0].inNetwork == .yes)
        #expect(onAnthem[0].fromMarketplace == true)
        #expect(onAnthem[0].confidence == .verified)
        #expect(onAnthem[1].inNetwork == .unknown, "an unmatched doctor still needs a lookup")

        let familyAnswer = OverrideValue(planKey: kaiser.key, kind: .doctor, itemName: "Dr. Jane Testdoctor", status: .yes, note: "")
        let onKaiser = ResolvedFindings.resolve(plan: kaiser, snapshot: snapshot, run: nil, overrides: [familyAnswer]).doctors
        #expect(onKaiser[0].inNetwork == .yes)
        #expect(onKaiser[0].userConfirmed == true)

        let work = LookupPlanner.work(for: snapshot, existing: nil, mode: .all)
        #expect(work.allSatisfy { $0.doctors.map(\.name) == ["Dr. Ana Lee"] }, "AI doesn't look up doctors the marketplace answered")
    }

    @Test func reportUsesMarketplaceWording() throws {
        let snapshot = try virginiaSnapshot()
        let markdown = ReportComposer.markdown(for: snapshot)
        for text in ["Family plan (3 people)", "Your premium, monthly", "| Full premium, monthly | $1,211 |", "| Savings, monthly | −$748 |",
                     "Rx deductible", "| HSA-eligible | Yes | No |", "_marketplace_", "Doctors in network",
                     "Copays after deductible", "Virginia's Insurance Marketplace", "Plan ID 88380VA0990018-01", "[plan brochure]("] {
            #expect(markdown.contains(text), "missing: \(text)")
        }
        for text in ["biweekly", "OPM", "Self and Family", "| Health account |"] {
            #expect(!markdown.contains(text), "FEHB wording: \(text)")
        }

        let writer = ReportComposer.writerInput(for: snapshot, lookups: nil, overrides: []).markdown
        for name in ["Dana", "Pat", "Quinn"] {
            #expect(writer.range(of: "\\b\(name)\\b", options: .regularExpression) == nil, "\(name) leaked to the model")
        }
        #expect(writer.contains("_marketplace_"), "the summary writer sees the marketplace's doctor answers")
        #expect(!writer.contains("90,000") && !writer.contains("90000"), "income never goes to the model")
    }

    @Test func promptsUseMarketplaceWording() throws {
        let snapshot = try virginiaSnapshot()
        let job = LookupJob(plan: snapshot.plans[0], medications: [MedicationQuery(name: "Metformin", dosage: "")],
                            doctors: [], zipCode: "22102", stateCode: "VA", enrollmentType: .selfAndFamily, market: .virginia)
        let task = LookupPrompts.task(job)
        #expect(task.contains("Marketplace plan ID: 88380VA0990018-01; metal level: Bronze"))
        #expect(task.contains("Official links from Virginia marketplace's plan data"))
        #expect(task.contains("- Plan brochure: https://"))
        #expect(task.contains("- Tier 1: Generic - 35% Coinsurance after deductible"))
        #expect(LookupPrompts.system(for: .virginia).contains("You research Virginia's Insurance Marketplace"))
        #expect(ReportChat.system(for: .virginia).contains("choose a plan during Open Enrollment"))
        #expect(ReportChat.system(for: .fehb).contains("choose a plan during Open Season"))
    }
}

struct CrossProgramReportTests {
    /// A marketplace report that compares against the family's current FEHB plan, without the tax credit.
    private func crossProgramSnapshot(taxCredit: Bool) throws -> ReportSnapshot {
        var snapshot = try virginiaSnapshot()
        let fehb = makePlan(key: "11|basic option", carrier: "Blue Cross", option: "Basic Option", biweekly: 100,
                            benefits: ["Type of account": "Not Applicable"])
        let plans = [fehb] + snapshot.plans
        snapshot = ReportSnapshot(
            title: snapshot.title, createdAt: snapshot.createdAt, planYear: 2027, zipCode: "22102", stateCode: "VA",
            countyName: "Fairfax", enrollmentType: .selfAndFamily, family: snapshot.family, doctors: snapshot.doctors,
            medications: snapshot.medications, usage: snapshot.usage, plans: plans, baselinePlanKey: fehb.key,
            estimates: [], dataCitation: "Marketplace source\n- OPM source", market: .virginia, includesTaxCredit: taxCredit
        )
        snapshot.estimates = plans.map {
            CostEngine.estimate(plan: $0, enrollmentType: .selfAndFamily, usage: snapshot.usage, includeTaxCredit: taxCredit)
        }
        return snapshot
    }

    @Test func comparesMarketplacePlansWithTheCurrentFEHBPlan() throws {
        let snapshot = try crossProgramSnapshot(taxCredit: false)
        #expect(snapshot.isCrossProgram)
        #expect(snapshot.coverageDescription == "Family plan (3 people) vs. FEHB Self and Family")
        #expect(snapshot.estimate(for: snapshot.plans[1])?.annualPremium == Decimal(string: "14532.6"), "full price × 12")
        #expect(snapshot.estimate(for: snapshot.plans[0])?.annualPremium == 2_600, "FEHB: 26 biweekly payments")

        let markdown = ReportComposer.markdown(for: snapshot)
        for text in ["| Your premium, per payment | $100 biweekly | $1,211 monthly | $1,622 monthly |",
                     "| Savings, monthly | — | Not applied | Not applied |",
                     "| Full premium, monthly | — | $1,211 |",
                     "Your current FEHB plan is shown for comparison", "**full price**",
                     "| Health account | None | — | — |", "| HSA-eligible | — | Yes | No |",
                     "- Marketplace source\n- OPM source", "Basic Option ★ current"] {
            #expect(markdown.contains(text), "missing: \(text)")
        }
        #expect(!markdown.contains("Your premium, monthly"))
    }

    @Test func taxCreditCanBeIncluded() throws {
        let snapshot = try crossProgramSnapshot(taxCredit: true)
        #expect(snapshot.estimate(for: snapshot.plans[1])?.annualPremium == Decimal(string: "5556.6"))
        let markdown = ReportComposer.markdown(for: snapshot)
        #expect(markdown.contains("| Savings, monthly | — | −$748 | −$748 |"))
        #expect(markdown.contains("the final amount is settled when you file taxes"))
    }

    @Test @MainActor func makeRecordsTheProgramAndTaxCredit() throws {
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "")
        household.stateCode = "VA"
        let plans = try samplePlans()
        let catalog = PlanCatalog(planYear: 2027, plans: plans,
                                  source: CatalogSource(origin: .marketplace, fileNames: [], importedAt: quotedAt), warnings: [])
        let fehb = makePlan(biweekly: 100)
        let snapshot = ReportSnapshot.make(
            title: "t", household: household, members: [FamilyMember(name: "Dana", relationship: .planHolder, birthYear: 1981, sortOrder: 0)],
            doctors: [], medications: [], market: .virginia, baseline: fehb, comparisons: [plans[0]], catalog: catalog,
            baselineCitation: "OPM source", includeTaxCredit: false, now: quotedAt
        )
        #expect(snapshot.resolvedMarket == .virginia)
        #expect(snapshot.includesTaxCredit == false)
        #expect(snapshot.plans.map(\.key) == [fehb.key, plans[0].key])
        #expect(snapshot.baselinePlanKey == fehb.key)
        #expect(snapshot.dataCitation.hasSuffix("\n- OPM source"))
        #expect(snapshot.estimate(for: plans[0])?.annualPremium == Decimal(string: "14532.6"))

        let fehbOnly = ReportSnapshot.make(title: "t", household: household, members: [], doctors: [], medications: [],
                                           baseline: fehb, comparisons: [], catalog: catalog, now: quotedAt)
        #expect(fehbOnly.resolvedMarket == .fehb)
        #expect(fehbOnly.includesTaxCredit == nil, "FEHB reports don't record a tax-credit choice")
    }

    @Test @MainActor func eachProgramKeepsItsOwnCurrentPlan() throws {
        let household = Household(zipCode: "22102", enrollmentType: .selfAndFamily, currentPlanName: "")
        let fehb = makePlan(key: "11|basic option", option: "Basic Option")
        let marketplace = try samplePlans()[0]
        household.setCurrentPlan(fehb)
        household.setCurrentPlan(marketplace)
        #expect(household.currentPlanKey(for: .fehb) == "11|basic option")
        #expect(household.currentPlanKey(for: .virginia) == "va|88380VA0990018-01")
        #expect(household.currentPlanName == fehb.displayName)
    }

    @Test @MainActor func upgradeMovesAMarketplaceCurrentPlan() throws {
        let container = try AppStore.makeContainer(inMemory: true)
        let context = container.mainContext
        try DefaultDataSeeder.seedIfNeeded(in: context)
        let household = try #require(try context.fetch(FetchDescriptor<Household>()).first)
        household.currentPlanKey = "va|88380VA0990018-01"
        household.seedVersion = 5
        try DefaultDataSeeder.seedIfNeeded(in: context)
        #expect(household.currentPlanKey.isEmpty)
        #expect(household.marketplaceCurrentPlanKey == "va|88380VA0990018-01")
    }
}
