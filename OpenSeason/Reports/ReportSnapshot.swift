import Foundation

/// Everything a report was built from, frozen at creation time so a saved
/// report always shows what it showed then, even after plan data or settings change.
struct ReportSnapshot: Codable, Sendable {
    struct Person: Codable, Sendable, Hashable {
        let name: String
        let relationship: FamilyRelationship
        let age: Int
    }

    struct DoctorEntry: Codable, Sendable, Hashable {
        let name: String
        let specialty: String
        let practice: String
        let location: String
        let patients: [String]
    }

    struct MedicationEntry: Codable, Sendable, Hashable {
        let name: String
        let dosage: String
        let notes: String
        let takenBy: [String]
        /// Optional so reports saved before these fields existed still load.
        var fillsPerYear: Int? = nil
        var pricePerFill: Decimal? = nil
    }

    var formatVersion = 1
    let title: String
    let createdAt: Date
    let planYear: Int
    let zipCode: String
    let stateCode: String
    let countyName: String
    let enrollmentType: EnrollmentType
    let family: [Person]
    let doctors: [DoctorEntry]
    let medications: [MedicationEntry]
    let usage: UsageAssumptions
    /// The baseline (current plan) comes first.
    let plans: [CatalogPlan]
    let baselinePlanKey: String
    var estimates: [PlanCostEstimate]
    let dataCitation: String

    func estimate(for plan: CatalogPlan) -> PlanCostEstimate? {
        estimates.first { $0.planKey == plan.key }
    }
}

extension ReportSnapshot {
    /// Builds a snapshot from current app data and runs the cost engine.
    @MainActor
    static func make(
        title: String,
        household: Household,
        members: [FamilyMember],
        doctors: [Doctor],
        medications: [Medication],
        baseline: CatalogPlan?,
        comparisons: [CatalogPlan],
        catalog: PlanCatalog,
        now: Date = .now
    ) -> ReportSnapshot {
        let year = Calendar.current.component(.year, from: now)
        let names: ([FamilyMember]) -> [String] = { $0.sorted { $0.sortOrder < $1.sortOrder }.map(\.name) }

        var plans = baseline.map { [$0] } ?? []
        for plan in comparisons where !plans.contains(where: { $0.key == plan.key }) {
            plans.append(plan)
        }
        let usage = household.usage
        let estimates = plans.map {
            CostEngine.estimate(plan: $0, enrollmentType: household.enrollmentType, usage: usage)
        }

        return ReportSnapshot(
            title: title,
            createdAt: now,
            planYear: catalog.planYear,
            zipCode: household.zipCode,
            stateCode: household.stateCode,
            countyName: household.countyName,
            enrollmentType: household.enrollmentType,
            family: members.sorted { $0.sortOrder < $1.sortOrder }.map {
                Person(name: $0.name, relationship: $0.relationship, age: $0.age(in: year))
            },
            doctors: doctors.sorted { $0.name < $1.name }.map {
                DoctorEntry(name: $0.name, specialty: $0.specialty, practice: $0.practice,
                            location: $0.location, patients: names($0.patients))
            },
            medications: medications.sorted { $0.name < $1.name }.map {
                MedicationEntry(name: $0.name, dosage: $0.dosage, notes: $0.notes, takenBy: names($0.patients),
                                fillsPerYear: $0.fillsPerYear,
                                pricePerFill: $0.pricePerFill > 0 ? Decimal($0.pricePerFill) : nil)
            },
            usage: usage,
            plans: plans,
            baselinePlanKey: baseline?.key ?? "",
            estimates: estimates,
            dataCitation: catalog.source.citation
        )
    }
}
