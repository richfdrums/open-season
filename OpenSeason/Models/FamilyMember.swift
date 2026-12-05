import Foundation
import SwiftData

enum FamilyRelationship: String, CaseIterable, Identifiable, Codable, Sendable {
    case planHolder
    case spouse
    case child
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .planHolder: "Self (plan holder)"
        case .spouse: "Spouse"
        case .child: "Child"
        case .other: "Other"
        }
    }
}

@Model
final class FamilyMember {
    var name: String
    var relationshipRaw: String
    /// Stored as a birth year so ages stay right from year to year.
    var birthYear: Int
    var sortOrder: Int
    var doctors: [Doctor] = []
    var medications: [Medication] = []

    init(name: String, relationship: FamilyRelationship, birthYear: Int, sortOrder: Int) {
        self.name = name
        self.relationshipRaw = relationship.rawValue
        self.birthYear = birthYear
        self.sortOrder = sortOrder
    }

    var relationship: FamilyRelationship {
        get { FamilyRelationship(rawValue: relationshipRaw) ?? .other }
        set { relationshipRaw = newValue.rawValue }
    }

    /// Approximate age (birthdays are not tracked).
    func age(in year: Int) -> Int {
        max(0, year - birthYear)
    }
}

enum CalendarYear {
    static var current: Int {
        Calendar.current.component(.year, from: .now)
    }
}
