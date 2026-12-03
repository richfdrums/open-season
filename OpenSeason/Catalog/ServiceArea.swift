import Foundation

/// Where the household lives, for plan availability.
struct CoverageLocation: Sendable, Hashable {
    var zip: String
    /// Two-letter state code, e.g. "VA".
    var state: String
    /// County FIPS code, e.g. 51059 (Fairfax County, VA). Nil if unknown.
    var countyFIPS: Int?
}

/// One row of OPM's service area file.
struct ServiceAreaRule: Codable, Sendable, Hashable {
    let nationwide: Bool
    let state: String
    let statewide: Bool
    let countyName: String
    let countyFIPS: Int?
    let countywide: Bool
    /// Set only when the plan covers part of a county.
    let zipCodes: [String]

    func covers(_ location: CoverageLocation) -> Bool {
        if nationwide { return true }
        guard state.caseInsensitiveCompare(location.state) == .orderedSame else { return false }
        if statewide { return true }
        if zipCodes.contains(location.zip) { return true }
        guard let countyFIPS, countyFIPS == location.countyFIPS else { return false }
        return countywide
    }
}

/// A county that appears in the service area file.
struct CountyOption: Sendable, Hashable, Identifiable {
    var id: Int { fips }
    let fips: Int
    let name: String
    let state: String
}

extension PlanCatalog {
    /// Counties named in any plan's service area, for one state.
    func counties(in state: String) -> [CountyOption] {
        var seen: [Int: CountyOption] = [:]
        for plan in plans {
            for rule in plan.serviceArea where rule.state == state {
                if let fips = rule.countyFIPS, !rule.countyName.isEmpty {
                    seen[fips] = CountyOption(fips: fips, name: rule.countyName.capitalized, state: state)
                }
            }
        }
        return seen.values.sorted { $0.name < $1.name }
    }

    /// States named in any plan's service area.
    var states: [String] {
        Set(plans.flatMap { $0.serviceArea.map(\.state) }.filter { !$0.isEmpty }).sorted()
    }

    func plansAvailable(at location: CoverageLocation) -> [CatalogPlan] {
        plans.filter { $0.isAvailable(at: location) }
    }
}
