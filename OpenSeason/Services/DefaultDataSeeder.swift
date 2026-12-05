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
    static let stateCode = "VA"
    static let countyFIPS = 51059
    static let countyName = "Fairfax"
    static let enrollmentType = EnrollmentType.selfAndFamily
    static let currentPlanName = "BCBS FEP Blue Basic"
    /// `CatalogPlan.key` for Blue Cross and Blue Shield Service Benefit Plan, Basic Option (plan code 11).
    static let currentPlanKey = "11|basic option"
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
    static let currentVersion = 6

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

        if household.seedVersion < 3 {
            // Location: only for the default ZIP code, and only if not set.
            if household.stateCode.isEmpty && household.zipCode == DefaultHousehold.zipCode {
                household.stateCode = DefaultHousehold.stateCode
                household.countyFIPS = DefaultHousehold.countyFIPS
                household.countyName = DefaultHousehold.countyName
            }
            // Link the default current plan to its catalog entry.
            if household.currentPlanKey.isEmpty && household.currentPlanName == DefaultHousehold.currentPlanName {
                household.currentPlanKey = DefaultHousehold.currentPlanKey
            }
            changed = true
        }

        if household.seedVersion < 5 {
            try replaceLegacyProviders(in: context)
            changed = true
        }

        if household.seedVersion < 6 {
            // Briefly, a Virginia plan could be saved as the (FEHB) current plan. Move it to its own field.
            if household.currentPlanKey.hasPrefix("va|") {
                household.marketplaceCurrentPlanKey = household.currentPlanKey
                household.currentPlanKey = ""
                household.currentPlanName = ""
            }
            changed = true
        }

        if household.seedVersion != currentVersion {
            household.seedVersion = currentVersion
            changed = true
        }

        if changed { try context.save() }
        return changed
    }

    /// Base URLs of providers no longer used (OpenCode Zen, local Ollama).
    static let legacyProviderHosts = ["opencode.ai", "localhost:11434"]

    /// Removes legacy provider profiles (and their Keychain keys), and adds OpenRouter if missing.
    private static func replaceLegacyProviders(in context: ModelContext) throws {
        let profiles = try context.fetch(FetchDescriptor<AIProviderProfile>())
        for profile in profiles where legacyProviderHosts.contains(where: { profile.baseURL.contains($0) }) {
            Keychain.delete(account: profile.keychainAccount)
            context.delete(profile)
        }
        let hasOpenRouter = profiles.contains { $0.baseURL.contains("openrouter.ai") && !$0.isDeleted }
        if !hasOpenRouter {
            context.insert(AIProviderProfile(preset: .openRouter))
        }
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
