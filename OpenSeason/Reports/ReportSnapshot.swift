import Foundation

/// Everything a report was built from, frozen at creation time so a saved
/// report always shows what it showed then, even after plan data or settings change.
/// The family's inputs (people, doctors, medications, usage) can be refreshed later with
/// "Update from Settings"; plans, premiums and location stay frozen.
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
        /// The doctor's marketplace directory ID, when matched (Virginia). Nil in older reports.
        var marketplaceProviderID: String? = nil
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
    var family: [Person]
    var doctors: [DoctorEntry]
    var medications: [MedicationEntry]
    var usage: UsageAssumptions
    /// The baseline (current plan) comes first.
    let plans: [CatalogPlan]
    let baselinePlanKey: String
    var estimates: [PlanCostEstimate]
    let dataCitation: String
    /// When the family's inputs were last refreshed from Settings (nil: never).
    var inputsUpdatedAt: Date? = nil
    /// The program whose plans the report compares. Nil in reports saved before markets existed,
    /// which are all FEHB. A marketplace report may use the family's current FEHB plan as its baseline.
    var market: Market? = nil
    /// Whether marketplace premiums include the premium tax credit. Nil (older reports) means yes.
    var includesTaxCredit: Bool? = nil

    var resolvedMarket: Market { market ?? .fehb }

    var appliesTaxCredit: Bool { includesTaxCredit ?? true }

    /// True when the plans come from more than one program (a marketplace report with an FEHB baseline).
    var isCrossProgram: Bool { plans.contains { $0.market != resolvedMarket } }

    /// How the household is covered, for the report's details line: the FEHB enrollment type,
    /// or the number of people on a marketplace plan.
    var coverageDescription: String {
        guard resolvedMarket == .virginia else { return enrollmentType.displayName }
        let people = plans.compactMap { $0.marketplace?.householdSize }.first ?? family.count
        let coverage = people == 1 ? "Individual plan (1 person)" : "Family plan (\(people) people)"
        return isCrossProgram ? "\(coverage) vs. FEHB \(enrollmentType.displayName)" : coverage
    }

    /// The marketplace's network status for a doctor on a plan, when the doctor was matched and the
    /// marketplace gave an answer (in or out of network). Otherwise AI lookups and the family decide.
    func marketplaceStatus(of doctor: DoctorEntry, on plan: CatalogPlan) -> MarketplaceQuote.ProviderStatus? {
        guard let id = doctor.marketplaceProviderID, let status = plan.marketplace?.provider(id),
              status.status != .unknown else { return nil }
        return status
    }

    func estimate(for plan: CatalogPlan) -> PlanCostEstimate? {
        estimates.first { $0.planKey == plan.key }
    }

    /// The plan's terms for this report's household.
    func terms(for plan: CatalogPlan) -> PlanTerms {
        plan.terms(for: enrollmentType, includeTaxCredit: appliesTaxCredit)
    }

    var inputs: ReportInputs {
        ReportInputs(family: family, doctors: doctors, medications: medications, usage: usage)
    }

    /// A copy with the family's inputs replaced. Plans, premiums and location are unchanged.
    func withInputs(_ inputs: ReportInputs, updatedAt: Date = .now) -> ReportSnapshot {
        var copy = self
        copy.family = inputs.family
        copy.doctors = inputs.doctors
        copy.medications = inputs.medications
        copy.usage = inputs.usage
        copy.inputsUpdatedAt = updatedAt
        copy.estimates = plans.map {
            CostEngine.estimate(plan: $0, enrollmentType: enrollmentType, usage: inputs.usage, medications: inputs.medications,
                                includeTaxCredit: appliesTaxCredit)
        }
        return copy
    }
}

/// The parts of a report that come from the family's settings.
struct ReportInputs: Sendable, Hashable {
    var family: [ReportSnapshot.Person]
    var doctors: [ReportSnapshot.DoctorEntry]
    var medications: [ReportSnapshot.MedicationEntry]
    var usage: UsageAssumptions

    /// Reads the current settings.
    @MainActor
    static func current(
        household: Household,
        members: [FamilyMember],
        doctors: [Doctor],
        medications: [Medication],
        now: Date = .now
    ) -> ReportInputs {
        let year = Calendar.current.component(.year, from: now)
        let names: ([FamilyMember]) -> [String] = { $0.sorted { $0.sortOrder < $1.sortOrder }.map(\.name) }
        return ReportInputs(
            family: members.sorted { $0.sortOrder < $1.sortOrder }.map {
                .init(name: $0.name, relationship: $0.relationship, age: $0.age(in: year))
            },
            doctors: doctors.sorted { $0.name < $1.name }.map {
                .init(name: $0.name, specialty: $0.specialty, practice: $0.practice,
                      location: $0.location, patients: names($0.patients),
                      marketplaceProviderID: $0.marketplaceProviderID.nonEmpty)
            },
            medications: medications.sorted { $0.name < $1.name }.map {
                .init(name: $0.name, dosage: $0.dosage, notes: $0.notes, takenBy: names($0.patients),
                      fillsPerYear: $0.fillsPerYear,
                      pricePerFill: $0.pricePerFill > 0 ? Decimal($0.pricePerFill) : nil)
            },
            usage: household.usage
        )
    }

    /// Plain-English differences from another set of inputs, e.g. "2 doctors added".
    func changes(since old: ReportInputs) -> [String] {
        var lines: [String] = []
        func describe(_ noun: String, _ plural: String, new: [String], old: [String], changed: Int) {
            let added = Set(new).subtracting(old).count
            let removed = Set(old).subtracting(new).count
            if added > 0 { lines.append("\(added) \(added == 1 ? noun : plural) added") }
            if removed > 0 { lines.append("\(removed) \(removed == 1 ? noun : plural) removed") }
            if changed > 0 { lines.append("\(changed) \(changed == 1 ? noun : plural) changed") }
        }
        func changedCount<T: Hashable>(_ new: [T], _ old: [T], name: (T) -> String) -> Int {
            let oldByName = Dictionary(old.map { (name($0), $0) }, uniquingKeysWith: { first, _ in first })
            return new.filter { item in oldByName[name(item)].map { $0 != item } ?? false }.count
        }
        describe("doctor", "doctors", new: doctors.map(\.name), old: old.doctors.map(\.name),
                 changed: changedCount(doctors, old.doctors, name: \.name))
        describe("medication", "medications", new: medications.map(\.name), old: old.medications.map(\.name),
                 changed: changedCount(medications, old.medications, name: \.name))
        if family.map(\.name) != old.family.map(\.name) || family.map(\.relationship) != old.family.map(\.relationship) {
            lines.append("family changed")
        }
        if usage != old.usage { lines.append("usage assumptions changed") }
        return lines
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
        market: Market = .fehb,
        baseline: CatalogPlan?,
        comparisons: [CatalogPlan],
        catalog: PlanCatalog,
        baselineCitation: String? = nil,
        includeTaxCredit: Bool = true,
        now: Date = .now
    ) -> ReportSnapshot {
        var plans = baseline.map { [$0] } ?? []
        for plan in comparisons where !plans.contains(where: { $0.key == plan.key }) {
            plans.append(plan)
        }
        let inputs = ReportInputs.current(household: household, members: members, doctors: doctors,
                                          medications: medications, now: now)
        let estimates = plans.map {
            CostEngine.estimate(plan: $0, enrollmentType: household.enrollmentType, usage: inputs.usage,
                                includeTaxCredit: includeTaxCredit)
        }
        // A baseline from another program (the current FEHB plan) cites its own data too.
        let citations = [catalog.source.citation] + (baselineCitation.map { [$0] } ?? [])
        return ReportSnapshot(
            title: title,
            createdAt: now,
            planYear: catalog.planYear,
            zipCode: household.zipCode,
            stateCode: household.stateCode,
            countyName: household.countyName,
            enrollmentType: household.enrollmentType,
            family: inputs.family,
            doctors: inputs.doctors,
            medications: inputs.medications,
            usage: inputs.usage,
            plans: plans,
            baselinePlanKey: baseline?.key ?? "",
            estimates: estimates,
            dataCitation: citations.joined(separator: "\n- "),
            market: market,
            includesTaxCredit: market == .virginia ? includeTaxCredit : nil
        )
    }
}
