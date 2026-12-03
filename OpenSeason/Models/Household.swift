import Foundation
import SwiftData

/// FEHB enrollment type. Premiums depend on it.
enum EnrollmentType: String, CaseIterable, Identifiable, Codable, Sendable {
    case selfOnly
    case selfPlusOne
    case selfAndFamily

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .selfOnly: "Self Only"
        case .selfPlusOne: "Self Plus One"
        case .selfAndFamily: "Self and Family"
        }
    }
}

/// The household's global inputs. There is exactly one.
@Model
final class Household {
    var zipCode: String
    var enrollmentTypeRaw: String
    /// Free text until the plan catalog exists (build step 2).
    var currentPlanName: String
    var createdAt: Date
    /// The last `DefaultDataSeeder` version applied to this store.
    var seedVersion: Int = 0

    init(
        zipCode: String,
        enrollmentType: EnrollmentType,
        currentPlanName: String,
        createdAt: Date = .now
    ) {
        self.zipCode = zipCode
        self.enrollmentTypeRaw = enrollmentType.rawValue
        self.currentPlanName = currentPlanName
        self.createdAt = createdAt
    }

    var enrollmentType: EnrollmentType {
        get { EnrollmentType(rawValue: enrollmentTypeRaw) ?? .selfAndFamily }
        set { enrollmentTypeRaw = newValue.rawValue }
    }
}

enum ZIPCode {
    /// A US 5-digit ZIP code.
    static func isValid(_ value: String) -> Bool {
        value.utf8.count == 5 && value.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }
}
