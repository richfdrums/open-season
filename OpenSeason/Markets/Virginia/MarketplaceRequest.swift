import Foundation

/// What the app sends Virginia's Insurance Marketplace to get a household's plans and savings.
///
/// Privacy: no names. Each person is sent as a relationship and a birth date made up from their birth
/// year (July 1), which gives the right age on Jan 1 of the plan year unless they were born on Jan 1.
/// Doctors are sent as the marketplace's own directory records, which the family chose in Settings.
struct MarketplaceRequest: Codable, Sendable, Hashable {
    enum Relationship: String, Codable, Sendable, Hashable {
        case primary = "SELF"
        case spouse = "SPOUSE"
        case child = "CHILD"
    }

    struct Member: Codable, Sendable, Hashable {
        let relationship: Relationship
        let birthYear: Int

        /// MM/DD/YYYY, as the marketplace expects.
        var dateOfBirth: String { "07/01/\(birthYear)" }

        /// Age on the first day of coverage (Jan 1), assuming a birthday later in the year.
        func ageAtCoverageStart(_ coverageYear: Int) -> Int { max(0, coverageYear - birthYear - 1) }
    }

    /// A doctor matched to the marketplace's provider directory.
    struct Provider: Codable, Sendable, Hashable {
        let id: String
        /// The record exactly as the marketplace's doctor search returned it.
        let record: JSONValue
    }

    let zipCode: String
    /// Five-digit county FIPS code, e.g. "51059".
    let countyFIPS: String
    let countyName: String
    let coverageYear: Int
    /// The household's expected yearly income (modified adjusted gross income), in dollars.
    let householdIncome: Int
    /// The primary person comes first.
    let members: [Member]
    let providers: [Provider]

    /// Changes when anything that affects the quote changes, so the app can tell when plans are out of date.
    var fingerprint: String {
        let parts = [zipCode, countyFIPS, "\(coverageYear)", "\(householdIncome)"]
            + members.map { "\($0.relationship.rawValue):\($0.birthYear)" }
            + providers.map(\.id).sorted()
        return String(ReportWriter.hash(parts.joined(separator: "|")).prefix(16))
    }

    /// e.g. "3 people (ages 45, 43 and 10)".
    var householdDescription: String {
        let ages = members.map { "\($0.ageAtCoverageStart(coverageYear))" }.formatted(.list(type: .and))
        return members.count == 1 ? "1 person (age \(ages))" : "\(members.count) people (ages \(ages))"
    }
}

enum MarketplaceError: LocalizedError, Equatable {
    /// The household is missing something the marketplace needs.
    case incomplete(String)
    /// The marketplace answered with something the app didn't expect.
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .incomplete(let message): message
        case .unexpected(let message): "Virginia's Insurance Marketplace: \(message)"
        }
    }
}

extension MarketplaceRequest {
    /// Builds the request from the household's settings, or explains what is missing.
    @MainActor
    static func make(
        household: Household,
        members: [FamilyMember],
        doctors: [Doctor],
        coverageYear: Int = VirginiaMarketplace.coverageYear
    ) throws -> MarketplaceRequest {
        guard ZIPCode.isValid(household.zipCode) else {
            throw MarketplaceError.incomplete("Enter a 5-digit ZIP code in Settings → Household.")
        }
        guard household.countyFIPS > 0 else {
            throw MarketplaceError.incomplete("Choose your county in Settings → Household.")
        }
        guard household.annualIncome > 0 else {
            throw MarketplaceError.incomplete("Enter your expected household income in Settings → Household. The marketplace needs it to estimate savings.")
        }
        let people = members.sorted { $0.sortOrder < $1.sortOrder }
        guard !people.isEmpty else {
            throw MarketplaceError.incomplete("Add the people who need coverage in Settings → Family.")
        }
        let primary = people.first { $0.relationship == .planHolder } ?? people[0]
        var hasSpouse = false
        let others = people.filter { $0 !== primary }.map { person -> Member in
            // The marketplace's quick quote knows only self, spouse and child. Other dependents count as children.
            if person.relationship == .spouse, !hasSpouse {
                hasSpouse = true
                return Member(relationship: .spouse, birthYear: person.birthYear)
            }
            return Member(relationship: .child, birthYear: person.birthYear)
        }
        let providers = doctors
            .sorted { $0.name < $1.name }
            .compactMap { doctor -> Provider? in
                guard !doctor.marketplaceProviderID.isEmpty, let data = doctor.marketplaceProviderData,
                      let record = try? JSONValue.parse(data) else { return nil }
                return Provider(id: doctor.marketplaceProviderID, record: record)
            }
        return MarketplaceRequest(
            zipCode: household.zipCode,
            countyFIPS: String(format: "%05d", household.countyFIPS),
            countyName: household.countyName,
            coverageYear: coverageYear,
            householdIncome: household.annualIncome,
            members: [Member(relationship: .primary, birthYear: primary.birthYear)] + others,
            providers: providers
        )
    }
}
