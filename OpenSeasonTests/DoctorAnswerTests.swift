import Foundation
import Testing
@testable import OpenSeason

struct DoctorAnswerTests {
    let standard = makePlan(key: "42|standard option", carrier: "Compass Rose", option: "Standard Option", brochure: "RI 71-028")
    let high = makePlan(key: "42|high option", carrier: "Compass Rose", option: "High Option", brochure: "RI 71-028")
    let regional = makePlan(key: "jc|high option", carrier: "Aetna", option: "High Option", nationwide: false, brochure: "RI 71-028")
    let other = makePlan(key: "11|basic option", carrier: "Blue Cross", option: "Basic Option")

    func snapshot() -> ReportSnapshot {
        ReportSnapshot(
            title: "T", createdAt: .now, planYear: 2027, zipCode: "22102", stateCode: "VA", countyName: "Fairfax",
            enrollmentType: .selfAndFamily, family: [],
            doctors: [.init(name: "Dr. Ana Lee", specialty: "Dermatology", practice: "", location: "", patients: [])],
            medications: [med("Skyrizi")], usage: simpleUsage(), plans: [standard, high, regional, other],
            baselinePlanKey: other.key, estimates: [], dataCitation: "c"
        )
    }

    @Test func networkGroupsNeedSameBrochureAndArea() {
        #expect(standard.networkGroup == high.networkGroup)
        #expect(standard.networkGroup != regional.networkGroup, "same brochure, different service area")
        #expect(standard.networkGroup != other.networkGroup)
    }

    @Test func doctorAnswersApplyAcrossTheNetwork() {
        let overrides = [
            OverrideValue(planKey: standard.key, kind: .doctor, itemName: "dr. ana lee", status: .yes, note: "Called",
                          networkGroup: standard.networkGroup),
            OverrideValue(planKey: standard.key, kind: .medication, itemName: "Skyrizi", status: .no, note: "",
                          networkGroup: standard.networkGroup),
        ]
        let shared = ResolvedFindings.resolve(plan: high, snapshot: snapshot(), run: nil, overrides: overrides)
        #expect(shared.doctors.first?.inNetwork == .yes)
        #expect(shared.doctors.first?.userConfirmed == true)
        #expect(shared.doctors.first?.sharedFrom == "Standard Option")
        #expect(shared.medications.first?.userConfirmed == nil, "drug lists can differ between options")

        let own = ResolvedFindings.resolve(plan: standard, snapshot: snapshot(), run: nil, overrides: overrides)
        #expect(own.doctors.first?.sharedFrom == nil)
        for plan in [regional, other] {
            #expect(ResolvedFindings.resolve(plan: plan, snapshot: snapshot(), run: nil, overrides: overrides).doctors.first?.userConfirmed == nil)
        }

        let markdown = ReportComposer.markdown(for: snapshot(), overrides: overrides)
        #expect(markdown.contains("from your answer for Standard Option (same network)"))
        #expect(markdown.contains("**You confirmed this** for Standard Option, which uses the same brochure"))
    }

    @Test func ownAnswerWinsAndOldAnswersFallBackToReportPlans() {
        let overrides = [
            OverrideValue(planKey: standard.key, kind: .doctor, itemName: "Dr. Ana Lee", status: .yes, note: ""), // no group saved
            OverrideValue(planKey: high.key, kind: .doctor, itemName: "Dr. Ana Lee", status: .no, note: ""),
        ]
        let highResult = ResolvedFindings.resolve(plan: high, snapshot: snapshot(), run: nil, overrides: overrides)
        #expect(highResult.doctors.first?.inNetwork == .no)
        #expect(highResult.doctors.first?.sharedFrom == nil)

        let fallback = ResolvedFindings.resolve(plan: high, snapshot: snapshot(), run: nil, overrides: [overrides[0]])
        #expect(fallback.doctors.first?.sharedFrom == "Standard Option")
    }

    @Test func doctorLookupsCanBeTurnedOff() throws {
        let work = LookupPlanner.work(for: snapshot(), existing: nil, mode: .missingOnly, includeDoctors: false)
        #expect(work.count == 4)
        #expect(work.allSatisfy { $0.doctors.isEmpty && $0.medications.count == 1 })
        #expect(LookupPlanner.pendingCount(for: snapshot(), existing: nil, includeDoctors: false) == 4)
        #expect(LookupPlanner.pendingCount(for: snapshot(), existing: nil) == 8)

        let defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
        #expect(LookupPlanner.includesDoctors(defaults), "on by default")
        defaults.set(false, forKey: LookupPlanner.includeDoctorsKey)
        #expect(!LookupPlanner.includesDoctors(defaults))
    }
}
