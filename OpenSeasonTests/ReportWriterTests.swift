import Foundation
import Testing
@testable import OpenSeason

struct ReportWriterTests {
    let current = makePlan(key: "11|basic option", carrier: "Current", benefits: tieredBenefits)
    let other = makePlan(key: "22|hdhp", carrier: "Other", biweekly: 50, benefits: hdhpBenefits)

    func snapshot() -> ReportSnapshot {
        ReportSnapshot(
            title: "Writer Report", createdAt: Date(timeIntervalSince1970: 1_796_000_000), planYear: 2027,
            zipCode: "22102", stateCode: "VA", countyName: "Fairfax", enrollmentType: .selfAndFamily,
            family: [.init(name: "Dana", relationship: .planHolder, age: 52), .init(name: "Pat", relationship: .spouse, age: 49),
                     .init(name: "Riley", relationship: .child, age: 17), .init(name: "Quinn", relationship: .child, age: 11)],
            doctors: [.init(name: "Dr. Ana Lee", specialty: "Dermatology", practice: "", location: "", patients: ["Pat", "Quinn"])],
            medications: [ReportSnapshot.MedicationEntry(name: "Skyrizi", dosage: "", notes: "", takenBy: ["Pat"])],
            usage: simpleUsage(), plans: [current, other], baselinePlanKey: current.key, estimates: [], dataCitation: "c"
        )
    }

    @Test func anonymizesFamilyNames() {
        let (anonymous, aliases) = snapshot().anonymized()
        #expect(anonymous.family.map(\.name) == ["Plan holder (52)", "Spouse (49)", "Child (17)", "Child (11)"])
        #expect(anonymous.medications.first?.takenBy == ["Spouse (49)"])
        #expect(anonymous.doctors.first?.patients == ["Spouse (49)", "Child (11)"])
        #expect(aliases["Spouse (49)"] == "Pat")
        #expect(aliases.count == 4)

        let markdown = ReportComposer.writerInput(for: snapshot(), lookups: nil, overrides: []).markdown
        for name in ["Dana", "Pat", "Riley", "Quinn"] {
            #expect(markdown.range(of: "\\b\(name)\\b", options: .regularExpression) == nil, "\(name) leaked to the model")
        }
        #expect(markdown.contains("Spouse (49)"))
    }

    @Test func distinguishesSameAgeLabels() {
        var twins = snapshot()
        twins.family = [.init(name: "A", relationship: .child, age: 11), .init(name: "B", relationship: .child, age: 11)]
        let aliases = twins.anonymized().aliases
        #expect(Set(aliases.keys) == ["Child (11)", "Child 2 (11)"])
    }

    @Test func restoresNamesLongestFirst() {
        let aliases = ["Child (11)": "Quinn", "Child 2 (11)": "Max", "Spouse (49)": "Pat"]
        #expect(ReportWriter.restoreNames(in: "Spouse (49) and Child 2 (11) and Child (11).", aliases: aliases)
            == "Pat and Max and Quinn.")
    }

    @Test func flagsAmountsNotInTheReport() {
        let source = "| Est. total | $11,066 | $9,500 |\nPremium $10,076.04"
        let summary = "Saves $1,566 a year ($11,066 vs $9,500). Premium is $10,076.04, or $10,076.00."
        #expect(ReportWriter.uncheckedAmounts(in: summary, source: source) == ["$1,566", "$10,076.00"])
        #expect(ReportWriter.normalize("$10,076.00") == "10076")
    }

    @Test func flattensHeadings() {
        #expect(ReportWriter.flattenHeadings("## Recommendation\nText\n#\n### Why") == "**Recommendation**\nText\n\n**Why**")
    }

    @Test func writesWithoutNamesAndRestoresThem() async throws {
        let input = ReportComposer.writerInput(for: snapshot(), lookups: nil, overrides: [])
        let client = ScriptedClient([.text("""
            **Recommendation:** Stay on your current plan.
            **Why:**
            - Spouse (49) takes Skyrizi; costs are $2,600 vs $1,234.
            """)])
        let narrative = try await ReportWriter(client: client, providerSummary: "OpenRouter · test")
            .write(report: input.markdown, aliases: input.aliases)

        #expect(narrative.text.contains("- Pat takes Skyrizi"))
        #expect(narrative.uncheckedAmounts == ["$1,234"])
        #expect(narrative.provider == "OpenRouter · test")
        #expect(narrative.basisHash == ReportWriter.hash(input.markdown))
        let request = try #require(client.requests.first)
        #expect(request.tools.isEmpty, "the writer gets no tools")
        guard case .user(let prompt) = try #require(request.messages.first) else { Issue.record("expected user prompt"); return }
        #expect(!prompt.contains("Pat"))
        #expect(request.system.contains("Use only facts and numbers that appear in the report"))
    }

    @Test func emptyOrRefusedSummariesFail() async {
        await #expect(throws: LLMError.badResponse("the model returned no summary")) {
            try await ReportWriter(client: ScriptedClient([.text("  ")]), providerSummary: "x").write(report: "r", aliases: [:])
        }
        let refusal = LLMResponse(turn: LLMAssistantTurn(text: "", toolCalls: [], providerContent: nil),
                                  stopReason: .refusal, usage: LLMUsage(), model: "m")
        await #expect(throws: LLMError.refusal) {
            try await ReportWriter(client: ScriptedClient([refusal]), providerSummary: "x").write(report: "r", aliases: [:])
        }
    }

    @Test func reportShowsSummaryAndMarksItStale() {
        let base = snapshot()
        let input = ReportComposer.writerInput(for: base, lookups: nil, overrides: [])
        let narrative = ReportNarrative(text: "**Recommendation:** Stay put.", model: "m", provider: "OpenRouter · m",
                                        createdAt: .now, basisHash: ReportWriter.hash(input.markdown),
                                        usage: LLMUsage(), uncheckedAmounts: ["$1,234"])

        let fresh = ReportComposer.markdown(for: base, narrative: narrative)
        let sections = fresh.components(separatedBy: "\n## ").map { $0.components(separatedBy: "\n").first ?? "" }
        #expect(sections.prefix(3).contains("Our take"), "summary comes right after the header")
        #expect(fresh.contains("**Recommendation:** Stay put."))
        #expect(!fresh.contains("Out of date"))
        #expect(fresh.contains("**Check these numbers:** $1,234 doesn't appear"))

        // An override changes the report, so the summary is now out of date.
        let overrides = [OverrideValue(planKey: current.key, kind: .doctor, itemName: "Dr. Ana Lee", status: .yes, note: "")]
        #expect(ReportComposer.markdown(for: base, overrides: overrides, narrative: narrative).contains("**Out of date:**"))
        #expect(!ReportComposer.markdown(for: base).contains("Our take"))
    }
}
