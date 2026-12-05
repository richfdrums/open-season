import Foundation
import SwiftData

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
    /// `Market.rawValue`. Stores made before markets existed are FEHB.
    var marketRaw: String = Market.fehb.rawValue
    /// Expected household income for the plan year, in dollars. Marketplace savings depend on it;
    /// it is sent only to the marketplace, never to an AI model. 0 means not set.
    var annualIncome: Int = 0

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

    var market: Market {
        get { Market(rawValue: marketRaw) ?? .fehb }
        set { marketRaw = newValue.rawValue }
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
