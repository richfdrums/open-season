import Foundation

/// The household's savings, as the marketplace estimated them.
struct MarketplaceSavings: Codable, Sendable, Hashable {
    /// The federal premium tax credit per month, if eligible.
    let monthlyTaxCredit: Decimal?
    /// The benchmark (second-lowest-cost silver) plan, before and after the tax credit.
    let benchmarkPremium: Decimal?
    let benchmarkPremiumAfterCredit: Decimal?
    /// Each person's eligibility as the marketplace labels it, e.g. "APTC", "CHIP", "MEDICAID".
    let memberEligibility: [String]
    let medicaidCount: Int
    let chipCount: Int
    let medicareCount: Int
    let stateSubsidyEligible: Bool

    /// Plain-English notes for people who may qualify for other coverage.
    var otherCoverageNotes: [String] {
        var notes: [String] = []
        if medicaidCount > 0 { notes.append("\(medicaidCount) may qualify for Medicaid (Cover Virginia)") }
        if chipCount > 0 { notes.append("\(chipCount) may qualify for FAMIS (Virginia's CHIP)") }
        if medicareCount > 0 { notes.append("\(medicareCount) may qualify for Medicare") }
        return notes
    }
}

/// A household's marketplace catalog: what was asked, and the savings that came back.
struct MarketplaceCatalogInfo: Codable, Sendable, Hashable {
    let request: MarketplaceRequest
    let savings: MarketplaceSavings
}

/// A county the marketplace serves for a ZIP code.
struct MarketplaceCounty: Sendable, Hashable, Identifiable {
    var id: Int { fips }
    let fips: Int
    let name: String
}

/// One result of the marketplace's doctor search.
struct MarketplaceProvider: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let specialties: [String]
    let addresses: [String]
    /// Miles from the household's ZIP code.
    let distance: Double?
    /// The record exactly as returned; saved and sent back when fetching plans.
    let record: JSONValue

    /// One line for lists and Settings, e.g. "Dr. Jane A Smith · Family Medicine · 123 Main St, Vienna".
    var summary: String {
        ([name] + [specialties.first, addresses.first].compactMap(\.self)).joined(separator: " · ")
    }
}

/// Turns the marketplace's JSON into the app's types.
enum MarketplaceParser {
    // MARK: Plans

    static func plans(from list: [JSONValue], request: MarketplaceRequest, quotedAt: Date) -> [CatalogPlan] {
        list.compactMap { plan(from: $0, request: request, quotedAt: quotedAt) }
    }

    static func plan(from json: JSONValue, request: MarketplaceRequest, quotedAt: Date) -> CatalogPlan? {
        guard let number = json["issuerPlanNumber"]?.stringValue, number.count == 16 else { return nil }
        let planID = "\(number.prefix(14))-\(number.suffix(2))"
        let name = text(json["name"]) ?? planID
        let householdSize = max(1, request.members.count)

        let costs = json["planCosts"]
        let deductibleKey = costs?["DEDUCTIBLE_MEDICAL"] != nil ? "DEDUCTIBLE_MEDICAL" : "DEDUCTIBLE_INTG_MED_DRUG"
        let maxKey = costs?["MAX_OOP_MEDICAL"] != nil ? "MAX_OOP_MEDICAL" : "MAX_OOP_INTG_MED_DRUG"

        let before = money(json["premiumBeforeCredit"]) ?? 0
        let after = money(json["premiumAfterCredit"]) ?? before
        let members = (json["planDetailsByMember"]?.arrayValue ?? []).map { member in
            MarketplaceQuote.MemberPremium(
                age: Int(member["age"]?.numberValue ?? 0),
                monthlyPremium: money(member["premium"]) ?? 0
            )
        }
        let quote = MarketplaceQuote(
            planID: planID,
            metalLevel: (text(json["level"]) ?? "").capitalized,
            hsaEligible: text(json["hsa"])?.lowercased() == "yes",
            networkName: text(json["networkName"]) ?? "",
            householdSize: householdSize,
            monthlyPremiumBeforeSavings: before,
            monthlySavings: max(0, before - after),
            monthlyPremium: after,
            members: members,
            deductible: limit(costs?[deductibleKey], householdSize: householdSize),
            drugDeductible: limit(costs?["DEDUCTIBLE_DRUG"], householdSize: householdSize),
            outOfPocketMax: limit(costs?[maxKey], householdSize: householdSize),
            drugOutOfPocketMax: limit(costs?["MAX_OOP_DRUG"], householdSize: householdSize),
            qualityRating: text(json["qualityRating"]),
            providers: providers(json["doctors"]?["doctors"]?.arrayValue ?? []),
            coverageYear: request.coverageYear,
            quotedAt: quotedAt
        )
        return CatalogPlan(
            key: "va|\(planID)",
            planCode: planID,
            optionName: name,
            carrierName: carrierName(text(json["issuer"]) ?? ""),
            planName: name,
            networkType: text(json["networkType"]) ?? "",
            optionType: quote.metalLevel,
            brochureNumber: "",
            brochureName: "",
            drugListIDs: "",
            phone: "",
            carrierURL: text(json["planBrochureUrl"]) ?? "",
            sbcURL: text(json["sbcUrl"]) ?? "",
            providerDirectoryURL: text(json["providerLink"]) ?? text(json["networkURL"]) ?? "",
            formularyURL: text(json["formularyUrl"]) ?? "",
            enrollmentCodes: EnrollmentCodes(),
            rates: [],
            inNetwork: benefitTexts(json["planTier1"]),
            outOfNetwork: benefitTexts(json["planOutNet"]),
            serviceArea: [ServiceAreaRule(
                nationwide: false, state: "VA", statewide: false, countyName: request.countyName,
                countyFIPS: Int(request.countyFIPS), countywide: true, zipCodes: [request.zipCode]
            )],
            marketplace: quote
        )
    }

    /// "HealthKeepers, Inc." → "HealthKeepers"; "Oscar Insurance Company" → "Oscar".
    static func carrierName(_ issuer: String) -> String {
        var name = issuer.trimmingCharacters(in: .whitespaces)
        for suffix in [", Inc.", ", Inc", " Inc.", " Insurance Company", " Health Insurance Company"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name
    }

    /// A deductible or out-of-pocket limit: "$5,500" for one person; "$11,000 family ($5,500 per person)" for more.
    static func limit(_ costs: JSONValue?, householdSize: Int) -> String? {
        guard let costs else { return nil }
        let individual = money(costs["inNetworkInd"])
        let family = money(costs["inNetworkFly"])
        let perPerson = money(costs["inNetworkFlyPerPerson"]) ?? individual
        if householdSize <= 1 { return individual.map(ReportComposer.money) }
        if let family {
            return "\(ReportComposer.money(family)) family" + (perPerson.map { " (\(ReportComposer.money($0)) per person)" } ?? "")
        }
        return perPerson.map { "\(ReportComposer.money($0)) per person" }
    }

    /// Benefit name → in-network text, e.g. "PRIMARY_VISIT" → "$30 Copay". Line breaks the site adds are removed.
    static func benefitTexts(_ json: JSONValue?) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in json?.objectValue ?? [:] {
            guard let display = text(value["displayVal"]) else { continue }
            result[key] = display.replacingOccurrences(of: "<br>", with: " ")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return result
    }

    static func providers(_ list: [JSONValue]) -> [MarketplaceQuote.ProviderStatus] {
        list.compactMap { record in
            guard let id = text(record["providerId_placeholder"]) else { return nil }
            var inNetwork: [String] = []
            var statuses: [String] = []
            let addresses = record["address"]?.arrayValue ?? []
            for address in addresses {
                let offices = address["addressIdList"]?.arrayValue ?? []
                let status = offices.compactMap { text($0["networkStatus"])?.lowercased() }
                statuses += status
                if status.contains("innetwork") { inNetwork.append(addressLine(address)) }
            }
            let status: TriState = statuses.contains("innetwork") ? .yes : statuses.contains("outnetwork") ? .no : .unknown
            return .init(providerID: id, name: providerName(record), status: status,
                         inNetworkAddresses: inNetwork, addressCount: addresses.count)
        }
    }

    // MARK: Savings

    static func savings(from json: JSONValue) -> MarketplaceSavings {
        let members = json["members"]?.arrayValue ?? []
        return MarketplaceSavings(
            monthlyTaxCredit: json["aptcEligible"]?.boolValue == false ? nil : money(json["aptc"]),
            benchmarkPremium: money(json["slspPremiumBeforeAptc"]),
            benchmarkPremiumAfterCredit: money(json["slspPremiumAfterAptc"]),
            memberEligibility: members.compactMap { text($0["memberEligibility"]) },
            medicaidCount: Int(json["noOfMedicaid"]?.numberValue ?? 0),
            chipCount: Int(json["noOfChip"]?.numberValue ?? 0),
            medicareCount: Int(json["noOfMedicare"]?.numberValue ?? 0),
            stateSubsidyEligible: members.contains { text($0["stateSubsidyEligible"])?.uppercased() == "Y" }
        )
    }

    // MARK: Counties and doctors

    /// `{"Fairfax": {"countyCode": "51059", "stateCode": "VA"}}` → Fairfax (51059). Only Virginia counties.
    static func counties(from json: JSONValue) -> [MarketplaceCounty] {
        (json.objectValue ?? [:]).compactMap { name, value in
            guard text(value["stateCode"])?.uppercased() == "VA",
                  let fips = text(value["countyCode"]).flatMap({ Int($0) }) else { return nil }
            return MarketplaceCounty(fips: fips, name: name)
        }
        .sorted { $0.name < $1.name }
    }

    static func doctorSearch(from json: JSONValue) -> [MarketplaceProvider] {
        (json["data"]?["providers"]?.arrayValue ?? []).compactMap { record in
            guard let id = text(record["providerId_placeholder"]) else { return nil }
            let addresses = record["address"]?.arrayValue ?? []
            var specialties: [String] = []
            for office in addresses.flatMap({ $0["addressIdList"]?.arrayValue ?? [] }) {
                for specialty in office["speciality"]?.arrayValue ?? [] {
                    if let value = text(specialty), !specialties.contains(value) { specialties.append(value) }
                }
            }
            return MarketplaceProvider(
                id: id,
                name: providerName(record),
                specialties: specialties,
                addresses: addresses.map(addressLine),
                distance: addresses.compactMap { $0["proximity"]?.numberValue }.min(),
                record: record
            )
        }
        .sorted { ($0.distance ?? .infinity) < ($1.distance ?? .infinity) }
    }

    static func providerName(_ record: JSONValue) -> String {
        if let organization = text(record["organizationName"]) { return organization.capitalized }
        let parts = ["prefix", "firstName", "middleName", "lastName"].compactMap { text(record[$0]) }
        return parts.map { $0.capitalized }.joined(separator: " ")
    }

    static func addressLine(_ address: JSONValue) -> String {
        let street = ["addLine1", "addLine2"].compactMap { text(address[$0])?.capitalized }.joined(separator: " ")
        let city = text(address["city"])?.capitalized
        return [street.isEmpty ? nil : street, city].compactMap(\.self).joined(separator: ", ")
    }

    // MARK: Values

    /// A non-empty string, from a string or number value.
    static func text(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let string):
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .number(let number):
            return number == number.rounded() ? String(Int(number)) : String(number)
        default:
            return nil
        }
    }

    /// Dollars from 1211.05, "490.40", "$748.0" or "11000". Nil for empty or "N/A".
    static func money(_ value: JSONValue?) -> Decimal? {
        guard let raw = text(value) else { return nil }
        let digits = raw.filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard !digits.isEmpty, let amount = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return CostEngine.rounded(amount)
    }
}
