import Foundation
import SwiftData

/// Default household values, so the app is ready on first launch.
enum DefaultHousehold {
    struct Member: Sendable {
        let name: String
        let relationship: FamilyRelationship
        let age: Int
    }

    static let zipCode = "22102"
    static let enrollmentType = EnrollmentType.selfAndFamily
    static let currentPlanName = "BCBS FEP Blue"
    /// The year the ages below were given in.
    static let agesAsOfYear = 2026
    static let members: [Member] = [
        Member(name: "Dana", relationship: .planHolder, age: 52),
        Member(name: "Pat", relationship: .spouse, age: 49),
        Member(name: "Riley", relationship: .child, age: 17),
        Member(name: "Quinn", relationship: .child, age: 11),
    ]
}

@MainActor
enum DefaultDataSeeder {
    /// Inserts the default household and family if no household exists yet.
    /// - Returns: `true` if it inserted data.
    @discardableResult
    static func seedIfNeeded(in context: ModelContext) throws -> Bool {
        guard try context.fetchCount(FetchDescriptor<Household>()) == 0 else { return false }

        context.insert(
            Household(
                zipCode: DefaultHousehold.zipCode,
                enrollmentType: DefaultHousehold.enrollmentType,
                currentPlanName: DefaultHousehold.currentPlanName
            )
        )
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
        try context.save()
        return true
    }
}
