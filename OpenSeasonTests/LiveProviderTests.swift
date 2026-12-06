import Foundation
import Testing
@testable import OpenSeason

/// Real network calls, off by default.
/// - Model list (no key): TEST_RUNNER_OPENSEASON_LIVE=1 xcodebuild test ...
/// - Lookup (paid): also set TEST_RUNNER_OPENROUTER_API_KEY=... (never commit a key).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENSEASON_LIVE"] == "1"))
struct LiveProviderTests {
    static var apiKey: String? { ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"]?.nonEmpty }

    static func config(model: String = ProviderPreset.openRouter.model) -> ProviderConfig {
        let preset = ProviderPreset.openRouter
        return ProviderConfig(name: preset.name, kind: preset.kind, baseURL: preset.baseURL, modelsURL: "",
                              model: model, maxTokensField: preset.maxTokensField,
                              requiresAPIKey: apiKey != nil, apiKey: apiKey)
    }

    @Test func openRouterListsDefaultModelWithTools() async throws {
        var config = Self.config()
        config.requiresAPIKey = false
        let models = try await LLMClientFactory.make(config).listModels()
        let deepseek = try #require(models.first { $0.id == ProviderPreset.openRouter.model })
        print("LIVE \(deepseek.id): \(deepseek.priceLabel ?? "-"), tools=\(String(describing: deepseek.supportsTools))")
        #expect(deepseek.supportsTools == true)
    }

    @Test(.enabled(if: apiKey != nil))
    func openRouterLooksUpFEPBlueBasic() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let plan = try #require(catalog.plan(withKey: "11|basic option"))
        let client = try LLMClientFactory.make(Self.config())
        let checks = await ConnectionTester.run(client)
        for check in checks { print("LIVE check \(check.title): \(check.passed) — \(check.detail)") }

        let store = DocumentStore(renderer: { url in try await WebPageRenderer.render(url) })
        let agent = LookupAgent(client: client, store: store)
        let job = LookupJob(
            plan: plan,
            medications: ["Skyrizi", "Wegovy", "Methylphenidate", "Climara Pro"].map { MedicationQuery(name: $0, dosage: "") },
            doctors: [], zipCode: "22102", stateCode: "VA", enrollmentType: .selfAndFamily
        )
        let result = await agent.run(job) { print("LIVE step: \($0)") }
        print("LIVE result: turns=\(result.turns) error=\(result.error ?? "none") usage=\(result.usage)")
        for finding in result.medications {
            print("LIVE finding: \(finding.medication) covered=\(finding.covered) tier=\(finding.tier ?? "-") PA=\(finding.priorAuthorization) conf=\(finding.confidence) note=\(finding.validationNote ?? "-") quote=\(finding.sourceQuote ?? "-")")
        }
        #expect(result.medications.count == 4)
    }
}

/// Real calls to Virginia's Insurance Marketplace for a fictional household, off by default:
/// TEST_RUNNER_OPENSEASON_LIVE=1 xcodebuild test ... -only-testing:OpenSeasonTests/LiveMarketplaceTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENSEASON_LIVE"] == "1"))
struct LiveMarketplaceTests {
    @Test func quotesAFictionalHousehold() async throws {
        let client = VirginiaMarketplaceClient()
        let counties = try await client.counties(zip: "22102")
        #expect(counties.contains { $0.fips == 51059 })

        let doctors = try await client.searchDoctors(name: "Smith", zip: "22102", miles: 5)
        let doctor = try #require(doctors.first)
        print("LIVE doctor: \(doctor.summary)")

        let request = MarketplaceRequest(
            zipCode: "22102", countyFIPS: "51059", countyName: "Fairfax", coverageYear: VirginiaMarketplace.coverageYear,
            householdIncome: 90_000,
            members: [.init(relationship: .primary, birthYear: 1981), .init(relationship: .spouse, birthYear: 1983),
                      .init(relationship: .child, birthYear: 2016)],
            providers: [.init(id: doctor.id, record: doctor.record)]
        )
        let quote = try await client.quote(request) { print("LIVE \($0)") }
        print("LIVE \(quote.plans.count) plans; tax credit \(String(describing: quote.savings.monthlyTaxCredit))")
        #expect(quote.plans.count > 20)
        #expect(quote.plans.allSatisfy { $0.marketplace?.members.count == 3 })
        let statuses = quote.plans.compactMap { $0.marketplace?.provider(doctor.id)?.status }
        print("LIVE \(doctor.name): in network on \(statuses.filter { $0 == .yes }.count) of \(statuses.count) plans")
        #expect(statuses.count == quote.plans.count)
    }
}
