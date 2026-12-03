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
    /// Two-letter state code, e.g. "VA". Empty until set.
    var stateCode: String = ""
    /// County FIPS code, e.g. 51059 (Fairfax County). 0 means not set.
    var countyFIPS: Int = 0
    var countyName: String = ""
    /// `CatalogPlan.key` of the current plan, e.g. "11|basic option". Empty until chosen.
    var currentPlanKey: String = ""
    /// JSON-encoded `UsageAssumptions`; nil means defaults.
    var usageData: Data?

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

    var coverageLocation: CoverageLocation {
        CoverageLocation(zip: zipCode, state: stateCode, countyFIPS: countyFIPS == 0 ? nil : countyFIPS)
    }

    var usage: UsageAssumptions {
        get { usageData.flatMap { try? JSONDecoder().decode(UsageAssumptions.self, from: $0) } ?? .defaults }
        set { usageData = try? JSONEncoder().encode(newValue) }
    }

    func setCurrentPlan(_ plan: CatalogPlan) {
        currentPlanKey = plan.key
        currentPlanName = plan.displayName
    }
}

enum ZIPCode {
    /// A US 5-digit ZIP code.
    static func isValid(_ value: String) -> Bool {
        value.utf8.count == 5 && value.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }
}
