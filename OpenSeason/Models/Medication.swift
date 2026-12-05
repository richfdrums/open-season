import Foundation
import SwiftData

@Model
final class Medication {
    var name: String
    /// Optional, e.g. "150 mg every 12 weeks". Can affect formulary tier and cost.
    var dosage: String
    var notes: String
    var createdAt: Date
    /// Prescription fills in a year (e.g. 12 for monthly, about 4 for every 12 weeks).
    var fillsPerYear: Int = 12
    /// Price of one fill before insurance, in dollars. 0 means unknown.
    /// Only needed for plans that charge coinsurance for this drug.
    var pricePerFill: Double = 0

    @Relationship(deleteRule: .nullify, inverse: \FamilyMember.medications)
    var patients: [FamilyMember] = []

    init(name: String, dosage: String = "", notes: String = "", createdAt: Date = .now) {
        self.name = name
        self.dosage = dosage
        self.notes = notes
        self.createdAt = createdAt
    }
}
