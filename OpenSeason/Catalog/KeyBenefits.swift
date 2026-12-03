import Foundation

/// Named access to the benefit columns we use most. Values are OPM's text, e.g. "$35 Copayment".
struct KeyBenefits: Sendable {
    let values: [String: String]

    subscript(column: String) -> String? {
        let value = values[column]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    }

    func deductible(for type: EnrollmentType) -> String? {
        self["Annual deductible (\(Self.label(type)))"]
    }

    func outOfPocketMaximum(for type: EnrollmentType) -> String? {
        self["Annual out-of-pocket maximum (\(Self.label(type)))"]
    }

    /// The prescription out-of-pocket maximum column spells Self and Family differently.
    func prescriptionOutOfPocketMaximum(for type: EnrollmentType) -> String? {
        let label = type == .selfAndFamily ? "Self and Family" : Self.label(type)
        return self["Annual Out-of-Pocket Maximum for Prescription (\(label))"]
    }

    var accountType: String? { self["Type of account"] }
    var preventiveCare: String? { self["Preventive Care"] }
    var primaryCareVisit: String? { self["Primary Care Office Visit"] }
    var specialistVisit: String? { self["Specialist Office Visit"] }
    var urgentCare: String? { self["Urgent Care"] }
    var emergencyCare: String? { self["Emergency Care"] }
    var mentalHealthVisit: String? { self["Professional Services (Mental Health and Substance Use Disorder)"] }
    var mailOrder: String? { self["Mail Order Pharmacy"] }

    /// Drug tiers 0–5 that have a value.
    var drugTiers: [(tier: Int, description: String)] {
        (0...5).compactMap { tier in self["Tier \(tier)"].map { (tier, $0) } }
    }

    static func label(_ type: EnrollmentType) -> String {
        switch type {
        case .selfOnly: "Self"
        case .selfPlusOne: "Self Plus One"
        case .selfAndFamily: "Self & Family"
        }
    }
}
