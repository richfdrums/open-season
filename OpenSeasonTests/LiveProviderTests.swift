import Foundation
import Testing
@testable import OpenSeason

/// Real network calls. Run with: TEST_RUNNER_OPENSEASON_LIVE=1 xcodebuild test ...
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENSEASON_LIVE"] == "1"))
struct LiveProviderTests {
    @Test func ollamaPassesConnectionTest() async throws {
        let preset = ProviderPreset.ollama
        let config = ProviderConfig(name: preset.name, kind: preset.kind, baseURL: preset.baseURL, modelsURL: "",
                                    model: preset.model, maxTokensField: preset.maxTokensField,
                                    requiresAPIKey: false, apiKey: nil)
        let client = try LLMClientFactory.make(config)
        let models = try await client.listModels()
        #expect(models.contains { $0.id == "gpt-oss:20b" })
        let checks = await ConnectionTester.run(client)
        for check in checks { print("LIVE \(check.title): \(check.passed ? "PASS" : "FAIL") — \(check.detail)") }
        let allPassed = checks.allSatisfy { $0.passed }
        #expect(allPassed)
    }

    @Test func openCodeZenListsFreeModels() async throws {
        let preset = ProviderPreset.openCodeZen
        let config = ProviderConfig(name: preset.name, kind: preset.kind, baseURL: preset.baseURL, modelsURL: preset.modelsURL,
                                    model: preset.model, maxTokensField: preset.maxTokensField,
                                    requiresAPIKey: false, apiKey: nil)
        let models = try await LLMClientFactory.make(config).listModels()
        let free = models.filter { $0.isFree == true }
        print("LIVE Zen free models: \(free.map(\.id))")
        #expect(free.contains { $0.id == preset.model })
    }
}

/// A real lookup: real model, real plan websites. Slow (minutes).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENSEASON_LIVE_LOOKUP"] == "1"))
struct LiveLookupTests {
    @Test func ollamaLooksUpFEPBlueBasic() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let plan = try #require(catalog.plan(withKey: "11|basic option"))
        let preset = ProviderPreset.ollama
        let client = try LLMClientFactory.make(ProviderConfig(
            name: preset.name, kind: preset.kind, baseURL: preset.baseURL, modelsURL: "", model: preset.model,
            maxTokensField: preset.maxTokensField, requiresAPIKey: false, apiKey: nil))
        let store = DocumentStore(renderer: { url in try await WebPageRenderer.render(url) })
        let agent = LookupAgent(client: client, store: store, maxTurns: 14)
        let job = LookupJob(plan: plan, medications: [MedicationQuery(name: "Methylphenidate", dosage: "")], doctors: [],
                            zipCode: "22102", stateCode: "VA", enrollmentType: .selfAndFamily)
        let result = await agent.run(job) { print("LIVE step: \($0)") }
        print("LIVE result: turns=\(result.turns) error=\(result.error ?? "none") usage=\(result.usage)")
        for finding in result.medications {
            print("LIVE finding: \(finding.medication) covered=\(finding.covered) tier=\(finding.tier ?? "-") conf=\(finding.confidence) url=\(finding.sourceURL ?? "-") quote=\(finding.sourceQuote ?? "-") note=\(finding.validationNote ?? "-") notes=\(finding.notes)")
        }
        #expect(result.medications.count == 1)
    }
}
