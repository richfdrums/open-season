import Foundation

/// The FEHB plan catalog for one plan year, built from OPM's public use files.
/// Read-only reference data, cached as JSON (not stored in SwiftData).
struct PlanCatalog: Codable, Sendable {
    /// Bump when the builder output changes, so old caches are rebuilt.
    static let formatVersion = 1

    var formatVersion: Int = PlanCatalog.formatVersion
    var planYear: Int
    var plans: [CatalogPlan]
    var source: CatalogSource
    /// Data problems found during import (rows that did not match).
    var warnings: [String]

    func plan(withKey key: String) -> CatalogPlan? {
        plans.first { $0.key == key }
    }
}

/// Where the catalog came from. OPM asks users to cite the file dates and date of access.
struct CatalogSource: Codable, Sendable, Hashable {
    enum Origin: String, Codable, Sendable {
        case bundled
        case downloaded
    }

    var origin: Origin
    var fileNames: [String]
    var importedAt: Date

    var citation: String {
        let files = fileNames.sorted().joined(separator: ", ")
        let how = origin == .bundled ? "bundled with the app" : "downloaded from OPM"
        return "Source: OPM FEHB Public Use Files (\(files)), \(how), imported \(importedAt.formatted(date: .abbreviated, time: .shortened))."
    }
}

/// One FEHB plan option, e.g. "Blue Cross and Blue Shield — Basic Option".
struct CatalogPlan: Codable, Sendable, Identifiable, Hashable {
    var id: String { key }

    /// Stable identity: "<plan code>|<normalized option name>", e.g. "11|basic option".
    let key: String
    let planCode: String
    let optionName: String
    let carrierName: String
    /// OPM "Plan Code Name", e.g. "Blue Cross and Blue Shield Service Benefit Plan Basic Option".
    let planName: String
    /// HMO, PPO, HMO/POS, EPO.
    let networkType: String
    /// Traditional, HDHP, CDHP.
    let optionType: String
    let brochureNumber: String
    let brochureName: String
    let drugListIDs: String
    let phone: String
    let carrierURL: String
    let sbcURL: String
    let providerDirectoryURL: String
    let formularyURL: String
    let enrollmentCodes: EnrollmentCodes
    let rates: [PlanRate]
    /// All benefit columns from the OPM benefits file, keyed by column header.
    let inNetwork: [String: String]
    let outOfNetwork: [String: String]
    let serviceArea: [ServiceAreaRule]

    var displayName: String { "\(carrierName) — \(optionName)" }

    /// Options described in the same brochure for the same service area (e.g. Compass Rose
    /// Standard and High) use the same provider network, so the family's doctor answers
    /// can be shared between them. Brochures that cover several regions are split by area.
    var networkGroup: String {
        let brochure = brochureNumber.trimmingCharacters(in: .whitespaces).uppercased()
        guard !brochure.isEmpty else { return key }
        let area = serviceArea.map { rule in
            [rule.nationwide ? "US" : "", rule.state.uppercased(), rule.statewide ? "all" : "",
             rule.countyFIPS.map(String.init) ?? "", rule.countywide ? "county" : "", rule.zipCodes.sorted().joined(separator: ",")]
                .joined(separator: "|")
        }.sorted().joined(separator: ";")
        return brochure + "#" + String(ReportWriter.hash(area).prefix(16))
    }

    var isNationwide: Bool { serviceArea.contains { $0.nationwide } }

    func isAvailable(at location: CoverageLocation) -> Bool {
        serviceArea.contains { $0.covers(location) }
    }

    func rate(
        for enrollmentType: EnrollmentType,
        rateType: String = PlanRate.activeEmployeeRateType,
        frequency: PayFrequency = .biweekly
    ) -> PlanRate? {
        rates.first {
            $0.enrollmentType == enrollmentType && $0.rateType == rateType && $0.frequency == frequency
        }
    }

    /// The enrollee's yearly premium for a non-postal active employee (26 biweekly pay periods).
    func annualEmployeePremium(for enrollmentType: EnrollmentType) -> Decimal? {
        rate(for: enrollmentType)?.employeePays.map { $0 * 26 }
    }

    var benefits: KeyBenefits { KeyBenefits(values: inNetwork) }
}

struct EnrollmentCodes: Codable, Sendable, Hashable {
    var selfOnly: String?
    var selfPlusOne: String?
    var selfAndFamily: String?

    subscript(type: EnrollmentType) -> String? {
        get {
            switch type {
            case .selfOnly: selfOnly
            case .selfPlusOne: selfPlusOne
            case .selfAndFamily: selfAndFamily
            }
        }
        set {
            switch type {
            case .selfOnly: selfOnly = newValue
            case .selfPlusOne: selfPlusOne = newValue
            case .selfAndFamily: selfAndFamily = newValue
            }
        }
    }

    var all: [String] { [selfOnly, selfPlusOne, selfAndFamily].compactMap(\.self) }
}

enum PayFrequency: String, Codable, Sendable, Hashable, CaseIterable {
    case biweekly = "Biweekly"
    case monthly = "Monthly"
    case everyFourWeeks = "Every Four weeks"
    case semiMonthly = "Semi-Monthly"
}

struct PlanRate: Codable, Sendable, Hashable {
    /// OPM's rate type for non-postal active employees.
    static let activeEmployeeRateType = "NP Active"

    let rateType: String
    let enrollmentType: EnrollmentType
    let frequency: PayFrequency
    let employeePays: Decimal?
    let governmentPays: Decimal?
}

extension EnrollmentType {
    /// Parses OPM labels: "Self", "Self Only", "Self Plus One", "Self & Family", "Self and Family".
    init?(opmLabel: String) {
        switch opmLabel.normalizedKey {
        case "self", "self only": self = .selfOnly
        case "self plus one", "self + one", "self+one": self = .selfPlusOne
        case "self & family", "self and family": self = .selfAndFamily
        default: return nil
        }
    }
}

extension String {
    /// Lowercased, trimmed, with runs of whitespace collapsed to one space.
    var normalizedKey: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
