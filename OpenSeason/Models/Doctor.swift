import Foundation
import SwiftData

@Model
final class Doctor {
    var name: String
    /// The doctor's "type", e.g. Primary care, Dermatology.
    var specialty: String
    var practice: String
    /// City, or address. Helps with network lookups.
    var location: String
    var notes: String
    var createdAt: Date

    @Relationship(deleteRule: .nullify, inverse: \FamilyMember.doctors)
    var patients: [FamilyMember] = []

    init(
        name: String,
        specialty: String,
        practice: String = "",
        location: String = "",
        notes: String = "",
        createdAt: Date = .now
    ) {
        self.name = name
        self.specialty = specialty
        self.practice = practice
        self.location = location
        self.notes = notes
        self.createdAt = createdAt
    }

    static let commonSpecialties = [
        "Primary care",
        "Pediatrics",
        "OB/GYN",
        "Dermatology",
        "Gastroenterology",
        "Endocrinology",
        "Psychiatry",
        "Psychology / therapy",
        "Cardiology",
        "Orthopedics",
        "Allergy / immunology",
        "Ophthalmology",
        "Urgent care",
    ]

    /// Surgical specialties, offered in their own submenu.
    static let surgicalSpecialties = [
        "General surgery",
        "Colorectal surgery",
        "Bariatric surgery",
        "Breast surgery",
        "Cardiothoracic surgery",
        "Vascular surgery",
        "Orthopedic surgery",
        "Spine surgery",
        "Hand surgery",
        "Neurosurgery",
        "Plastic surgery",
        "ENT (otolaryngology)",
        "Urology",
        "Oral / maxillofacial surgery",
        "Surgical oncology",
        "Pediatric surgery",
    ]
}
