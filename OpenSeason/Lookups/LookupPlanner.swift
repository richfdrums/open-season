import Foundation

/// Decides what to look up for a report, and merges new results into earlier ones.
enum LookupPlanner {
    enum Mode: Sendable {
        /// Only items without an answer: new medications or doctors, and plans that stopped early.
        case missingOnly
        /// Everything again, replacing earlier findings.
        case all
    }

    struct Work: Sendable {
        let plan: CatalogPlan
        let medications: [MedicationQuery]
        let doctors: [DoctorQuery]
    }

    /// UserDefaults key for Settings → AI → "Look up doctors with AI" (on unless turned off).
    static let includeDoctorsKey = "lookups.includeDoctors"

    static func includesDoctors(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: includeDoctorsKey) as? Bool ?? true
    }

    /// Plans with something to look up, and just those items. With `includeDoctors` off,
    /// only medications are looked up.
    static func work(for snapshot: ReportSnapshot, existing: LookupRun?, mode: Mode, includeDoctors: Bool = true) -> [Work] {
        snapshot.plans.compactMap { plan in
            let result = mode == .all ? nil : existing?.result(for: plan.key)
            let medications = snapshot.medications
                .filter { entry in !isAnswered(result?.medications.first { $0.medication.lowercased() == entry.name.lowercased() }) }
                .map { MedicationQuery(name: $0.name, dosage: $0.dosage) }
            let doctors = (includeDoctors ? snapshot.doctors : [])
                .filter { entry in snapshot.marketplaceStatus(of: entry, on: plan) == nil }
                .filter { entry in !isAnswered(result?.doctors.first { $0.doctor.lowercased() == entry.name.lowercased() }) }
                .map { DoctorQuery(name: $0.name, specialty: $0.specialty, practice: $0.practice, location: $0.location) }
            guard !medications.isEmpty || !doctors.isEmpty else { return nil }
            return Work(plan: plan, medications: medications, doctors: doctors)
        }
    }

    /// Number of plan × item lookups still to do.
    static func pendingCount(for snapshot: ReportSnapshot, existing: LookupRun?, includeDoctors: Bool = true) -> Int {
        work(for: snapshot, existing: existing, mode: .missingOnly, includeDoctors: includeDoctors)
            .reduce(0) { $0 + $1.medications.count + $1.doctors.count }
    }

    /// A finding counts as answered if the model recorded it (even as "unknown").
    /// Placeholders the app filled in for items the model never recorded don't count.
    static func isAnswered(_ finding: MedicationFinding?) -> Bool {
        guard let finding else { return false }
        return !(finding.placeholder ?? isLegacyPlaceholder(finding.notes))
    }

    static func isAnswered(_ finding: DoctorFinding?) -> Bool {
        guard let finding else { return false }
        return !(finding.placeholder ?? isLegacyPlaceholder(finding.details))
    }

    /// Results saved before the placeholder flag existed used these notes.
    static func isLegacyPlaceholder(_ note: String) -> Bool {
        note == "Not found during the lookup." || note.hasPrefix("Lookup stopped early")
    }

    /// Adds one plan's new result to the run, keeping earlier answers for items it didn't cover.
    static func merge(_ result: PlanLookupResult, into run: LookupRun) -> LookupRun {
        var run = run
        guard let index = run.results.firstIndex(where: { $0.planKey == result.planKey }) else {
            run.results.append(result)
            return run
        }
        let old = run.results[index]
        var merged = result
        let newMedications = Set(result.medications.map { $0.medication.lowercased() })
        merged.medications = old.medications.filter { !newMedications.contains($0.medication.lowercased()) } + result.medications
        let newDoctors = Set(result.doctors.map { $0.doctor.lowercased() })
        merged.doctors = old.doctors.filter { !newDoctors.contains($0.doctor.lowercased()) } + result.doctors
        merged.usage = old.usage + result.usage
        merged.turns = old.turns + result.turns
        merged.startedAt = old.startedAt
        merged.log = old.log + result.log
        run.results[index] = merged
        return run
    }
}
