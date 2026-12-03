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
