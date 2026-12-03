import Foundation
import SwiftData

@Model
final class Medication {
    var name: String
    /// Optional, e.g. "150 mg every 12 weeks". Can affect formulary tier and cost.
    var dosage: String
    var notes: String
    var createdAt: Date

    @Relationship(deleteRule: .nullify, inverse: \FamilyMember.medications)
    var patients: [FamilyMember] = []

    init(name: String, dosage: String = "", notes: String = "", createdAt: Date = .now) {
        self.name = name
        self.dosage = dosage
        self.notes = notes
        self.createdAt = createdAt
    }
}
