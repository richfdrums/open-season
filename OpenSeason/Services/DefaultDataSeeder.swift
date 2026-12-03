import Foundation
import SwiftData

/// Default household values, so the app is ready on first launch.
enum DefaultHousehold {
    struct Member: Sendable {
        let name: String
        let relationship: FamilyRelationship
        let age: Int
    }

    struct MedicationDefault: Sendable {
        let name: String
        let notes: String
        let takenBy: [String]
    }

    static let zipCode = "22102"
    static let enrollmentType = EnrollmentType.selfAndFamily
    static let currentPlanName = "BCBS FEP Blue Basic"
    /// The year the ages below were given in.
    static let agesAsOfYear = 2026
    static let members: [Member] = [
        Member(name: "Dana", relationship: .planHolder, age: 52),
        Member(name: "Pat", relationship: .spouse, age: 49),
        Member(name: "Riley", relationship: .child, age: 17),
        Member(name: "Quinn", relationship: .child, age: 11),
    ]
    static let medications: [MedicationDefault] = [
        MedicationDefault(name: "Skyrizi", notes: "", takenBy: ["Pat"]),
        MedicationDefault(name: "Wegovy", notes: "", takenBy: ["Pat"]),
        MedicationDefault(name: "Methylphenidate", notes: "", takenBy: ["Quinn"]),
        MedicationDefault(name: "Climara Pro", notes: "Estrogen patch", takenBy: ["Dana"]),
    ]
}

/// Adds default data in versioned steps. Each step runs once per store, so
/// existing stores get new defaults, and user edits and deletions stay as they are.
@MainActor
enum DefaultDataSeeder {
    static let currentVersion = 2

    /// Plan name written by seed version 1, before the plan option was known.
    static let versionOneCurrentPlanName = "BCBS FEP Blue"

    /// - Returns: `true` if it changed any data.
    @discardableResult
    static func seedIfNeeded(in context: ModelContext) throws -> Bool {
        var changed = false

        let household: Household
        if let existing = try context.fetch(FetchDescriptor<Household>()).first {
            household = existing
        } else {
            household = Household(
                zipCode: DefaultHousehold.zipCode,
                enrollmentType: DefaultHousehold.enrollmentType,
                currentPlanName: DefaultHousehold.currentPlanName
            )
            context.insert(household)
            insertFamily(in: context)
            changed = true
        }

        if household.seedVersion < 2 {
            if household.currentPlanName == versionOneCurrentPlanName {
                household.currentPlanName = DefaultHousehold.currentPlanName
            }
            try insertMedications(in: context)
            changed = true
        }

        if household.seedVersion != currentVersion {
            household.seedVersion = currentVersion
            changed = true
        }

        if changed { try context.save() }
        return changed
    }

    private static func insertFamily(in context: ModelContext) {
        for (index, member) in DefaultHousehold.members.enumerated() {
            context.insert(
                FamilyMember(
                    name: member.name,
                    relationship: member.relationship,
                    birthYear: DefaultHousehold.agesAsOfYear - member.age,
                    sortOrder: index
                )
            )
        }
    }

    /// Adds each default medication unless one with the same name exists.
    /// Links it to family members by name; names that don't match are skipped.
    private static func insertMedications(in context: ModelContext) throws {
        let existingNames = Set(try context.fetch(FetchDescriptor<Medication>()).map { $0.name.lowercased() })
        let members = try context.fetch(FetchDescriptor<FamilyMember>())

        for defaultMedication in DefaultHousehold.medications
        where !existingNames.contains(defaultMedication.name.lowercased()) {
            let medication = Medication(name: defaultMedication.name, notes: defaultMedication.notes)
            context.insert(medication)
            medication.patients = members.filter { defaultMedication.takenBy.contains($0.name) }
        }
    }
}
