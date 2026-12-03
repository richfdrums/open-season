import Foundation
import SwiftData
import Testing
@testable import OpenSeason

struct IncrementalLookupTests {
    let planA = makePlan(key: "11|basic option", carrier: "A", benefits: tieredBenefits)
    let planB = makePlan(key: "22|hdhp", carrier: "B", benefits: hdhpBenefits)

    func snapshot(meds: [String] = ["Skyrizi", "Wegovy"], doctors: [String] = []) -> ReportSnapshot {
        ReportSnapshot(
            title: "T", createdAt: .now, planYear: 2027, zipCode: "22102", stateCode: "VA", countyName: "Fairfax",
            enrollmentType: .selfAndFamily, family: [],
            doctors: doctors.map { .init(name: $0, specialty: "Dermatology", practice: "", location: "", patients: []) },
            medications: meds.map { med($0) }, usage: simpleUsage(), plans: [planA, planB],
            baselinePlanKey: planA.key, estimates: [], dataCitation: "c"
        )
    }

    func result(_ plan: CatalogPlan, meds: [MedicationFinding], doctors: [DoctorFinding] = [], error: String? = nil) -> PlanLookupResult {
        PlanLookupResult(planKey: plan.key, planName: plan.displayName, medications: meds, doctors: doctors,
                         model: "m", usage: LLMUsage(inputTokens: 100, outputTokens: 10, cost: 0.01), turns: 3,
                         startedAt: .distantPast, finishedAt: .now, error: error, log: ["old"])
    }

    func run(_ results: [PlanLookupResult]) -> LookupRun {
        LookupRun(provider: "OpenRouter · m", startedAt: .distantPast, finishedAt: .now, results: results, problems: [])
    }

    @Test func onlyNewDoctorsAreLookedUpAfterDrugs() {
        // The first run checked both drugs on both plans; then a doctor was added.
        let existing = run([
            result(planA, meds: [finding("Skyrizi", tier: 4), finding("Wegovy", covered: .unknown, confidence: .unknown)]),
            result(planB, meds: [finding("Skyrizi", tier: 2), finding("Wegovy", tier: 2)]),
        ])
        let work = LookupPlanner.work(for: snapshot(doctors: ["Dr. Ana Lee"]), existing: existing, mode: .missingOnly)
        #expect(work.map(\.plan.key) == [planA.key, planB.key])
        #expect(work.allSatisfy { $0.medications.isEmpty }, "drugs already answered, even \"unknown\" ones, aren't redone")
        #expect(work.allSatisfy { $0.doctors.map(\.name) == ["Dr. Ana Lee"] })
        #expect(LookupPlanner.pendingCount(for: snapshot(doctors: ["Dr. Ana Lee"]), existing: existing) == 2)
    }

    @Test func placeholdersAndMissingPlansAreRetried() {
        // Plan A stopped early before recording Wegovy; plan B never ran.
        let existing = run([result(planA, meds: [finding("Skyrizi", tier: 4), .notFound("Wegovy", note: "Lookup stopped early: timeout")],
                                   error: "timeout")])
        let work = LookupPlanner.work(for: snapshot(), existing: existing, mode: .missingOnly)
        #expect(work.first { $0.plan.key == planA.key }?.medications.map(\.name) == ["Wegovy"])
        #expect(work.first { $0.plan.key == planB.key }?.medications.map(\.name) == ["Skyrizi", "Wegovy"])
    }

    @Test func legacyPlaceholdersWithoutTheFlagAreRetried() {
        var legacy = finding("Wegovy", covered: .unknown, confidence: .unknown)
        legacy.notes = "Not found during the lookup."
        legacy.placeholder = nil
        #expect(!LookupPlanner.isAnswered(legacy))
        var answered = legacy
        answered.notes = "Not on the drug list."
        #expect(LookupPlanner.isAnswered(answered))
    }

    @Test func nothingToDoWhenComplete() {
        let existing = run([
            result(planA, meds: [finding("Skyrizi", tier: 4), finding("Wegovy", tier: 3)]),
            result(planB, meds: [finding("Skyrizi", tier: 2), finding("Wegovy", tier: 2)]),
        ])
        #expect(LookupPlanner.work(for: snapshot(), existing: existing, mode: .missingOnly).isEmpty)
        #expect(LookupPlanner.work(for: snapshot(), existing: existing, mode: .all).count == 2, "redo-all ignores earlier answers")
    }

    @Test func mergeKeepsEarlierAnswersAndAddsNewOnes() {
        let existing = run([result(planA, meds: [finding("Skyrizi", tier: 4), .notFound("Wegovy", note: "Not found during the lookup.")])])
        var doctor = DoctorFinding.notFound("Dr. Ana Lee", note: "Directory is a search form.", checkURL: nil)
        doctor.placeholder = nil
        var newer = result(planA, meds: [finding("Wegovy", tier: 3)], doctors: [doctor])
        newer.log = ["new"]
        let merged = LookupPlanner.merge(newer, into: existing)
        let plan = merged.result(for: planA.key)
        #expect(plan?.medications.map(\.medication) == ["Skyrizi", "Wegovy"])
        #expect(plan?.medications.first { $0.medication == "Wegovy" }?.tierNumber == 3, "placeholder replaced")
        #expect(plan?.doctors.map(\.doctor) == ["Dr. Ana Lee"])
        #expect(plan?.usage.inputTokens == 200)
        #expect(plan?.usage.cost == 0.02)
        #expect(plan?.turns == 6)
        #expect(plan?.log == ["old", "new"])
        #expect(plan?.startedAt == .distantPast)

        let added = LookupPlanner.merge(result(planB, meds: [finding("Skyrizi", tier: 2)]), into: merged)
        #expect(added.results.map(\.planKey) == [planA.key, planB.key])
    }

    @Test func collectorMarksUnrecordedItemsAsPlaceholders() async {
        let collector = FindingsCollector(job: lookupJob(), store: DocumentStore(session: MockURLProtocol.session()))
        _ = await collector.recordMedication(medicationArgs("Skyrizi", confidence: "likely", url: nil, quote: nil))
        let results = await collector.results(note: "Not found during the lookup.")
        #expect(results.medications.first?.placeholder == nil, "recorded by the model")
        #expect(results.doctors.first?.placeholder == true, "filled in by the app")
    }

    @Test func inputChangesAndUpdate() {
        let old = snapshot(meds: ["Skyrizi", "Wegovy"], doctors: [])
        var newInputs = old.inputs
        newInputs.doctors = [.init(name: "Dr. Ana Lee", specialty: "Dermatology", practice: "", location: "", patients: ["Pat"]),
                             .init(name: "Dr. Bo Park", specialty: "Pediatrics", practice: "", location: "", patients: ["Quinn"])]
        newInputs.medications = [med("Skyrizi", fills: 4), med("Climara Pro")]
        #expect(newInputs.changes(since: old.inputs) == [
            "2 doctors added", "1 medication added", "1 medication removed", "1 medication changed",
        ])
        #expect(old.inputs.changes(since: old.inputs).isEmpty)

        let updated = old.withInputs(newInputs, updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(updated.doctors.count == 2)
        #expect(updated.plans.map(\.key) == old.plans.map(\.key), "plans stay frozen")
        #expect(updated.createdAt == old.createdAt)
        #expect(updated.inputsUpdatedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(ReportComposer.markdown(for: updated).contains("Family details updated"))
    }

    @Test func snapshotsSavedBeforeInputUpdatesStillLoad() throws {
        var json = try JSONValue.parse(JSONEncoder().encode(snapshot()))
        guard case .object(var object) = json else { Issue.record("not an object"); return }
        object["inputsUpdatedAt"] = nil
        json = .object(object)
        let decoded = try JSONDecoder().decode(ReportSnapshot.self, from: json.jsonData())
        #expect(decoded.inputsUpdatedAt == nil)
    }
}
