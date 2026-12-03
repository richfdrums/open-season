import Foundation

/// Builds the catalog from the four OPM tables. Pure: no file or network access.
enum PlanCatalogBuilder {
    struct Tables: Sendable {
        var planKey: XLSXTable
        var rates: XLSXTable
        var benefits: XLSXTable
        var serviceArea: XLSXTable
    }

    enum BuildError: LocalizedError {
        case missingColumns(file: String, columns: [String])
        case noPlans

        var errorDescription: String? {
            switch self {
            case .missingColumns(let file, let columns):
                "The \(file) file is missing expected columns: \(columns.joined(separator: ", ")). OPM may have changed its format."
            case .noPlans:
                "The plan key file has no plans."
            }
        }
    }

    static func planKey(planCode: String, optionName: String) -> String {
        "\(planCode.normalizedKey)|\(optionName.normalizedKey)"
    }

    static func build(_ tables: Tables) throws -> (plans: [CatalogPlan], warnings: [String]) {
        try require(tables.planKey, "plan key", [
            "Carrier Name", "Plan Option Name", "Plan Code", "Plan Code Name", "Enrollment Code", "Enrollment Type",
        ])
        try require(tables.rates, "rates", [
            "Plan Code", "Enrollment Code", "Rate Type", "Enrollment Type", "Biweekly/Monthly", "Employee Pays",
            "Government Pays",
        ])
        try require(tables.benefits, "plan benefits", ["Plan Option Name", "Plan Code", "In-network/out-of-network"])
        try require(tables.serviceArea, "service area", ["Plan Code", "Enrollment Code", "Nationwide (Y/N)", "State code"])

        var warnings: [String] = []
        var drafts = planDrafts(from: tables.planKey, warnings: &warnings)
        guard !drafts.isEmpty else { throw BuildError.noPlans }

        var keyByEnrollmentCode: [String: String] = [:]
        var keyByDigitSet: [String: String] = [:]
        for draft in drafts.values {
            for code in draft.enrollmentCodes.all {
                keyByEnrollmentCode[code.normalizedKey] = draft.key
            }
            keyByDigitSet[digitSetKey(planCode: draft.planCode, codes: draft.enrollmentCodes.all)] = draft.key
        }

        attachRates(tables.rates, to: &drafts, keyByEnrollmentCode: keyByEnrollmentCode, warnings: &warnings)
        attachBenefits(tables.benefits, to: &drafts, warnings: &warnings)
        attachServiceArea(tables.serviceArea, to: &drafts, keyByDigitSet: keyByDigitSet, warnings: &warnings)

        for draft in drafts.values {
            if draft.rates.isEmpty { warnings.append("No rates for \(draft.displayName).") }
            if draft.inNetwork.isEmpty { warnings.append("No benefits for \(draft.displayName).") }
            if draft.serviceArea.isEmpty { warnings.append("No service area for \(draft.displayName).") }
        }

        let plans = drafts.values.map(\.plan).sorted {
            ($0.carrierName, $0.optionName) < ($1.carrierName, $1.optionName)
        }
        return (plans, warnings.sorted())
    }

    // MARK: - Steps

    private static func planDrafts(from table: XLSXTable, warnings: inout [String]) -> [String: Draft] {
        var drafts: [String: Draft] = [:]
        for row in table.rows {
            let planCode = row["Plan Code", default: ""]
            let optionName = row["Plan Option Name", default: ""]
            guard !planCode.isEmpty, !optionName.isEmpty else { continue }
            let key = planKey(planCode: planCode, optionName: optionName)

            var draft = drafts[key] ?? Draft(key: key, planCode: planCode, optionName: optionName, row: row)
            if let type = EnrollmentType(opmLabel: row["Enrollment Type", default: ""]) {
                draft.enrollmentCodes[type] = row["Enrollment Code", default: ""]
            } else {
                warnings.append("Unknown enrollment type \"\(row["Enrollment Type", default: ""])\" in plan key.")
            }
            drafts[key] = draft
        }
        return drafts
    }

    private static func attachRates(
        _ table: XLSXTable,
        to drafts: inout [String: Draft],
        keyByEnrollmentCode: [String: String],
        warnings: inout [String]
    ) {
        var unmatched = Set<String>()
        for row in table.rows {
            let code = row["Plan Code", default: ""] + integerText(row["Enrollment Code", default: ""])
            guard let key = keyByEnrollmentCode[code.normalizedKey] else {
                unmatched.insert(code)
                continue
            }
            guard
                let type = EnrollmentType(opmLabel: row["Enrollment Type", default: ""]),
                let frequency = PayFrequency(rawValue: row["Biweekly/Monthly", default: ""])
            else { continue }
            drafts[key]?.rates.append(
                PlanRate(
                    rateType: row["Rate Type", default: ""],
                    enrollmentType: type,
                    frequency: frequency,
                    employeePays: money(row["Employee Pays", default: ""]),
                    governmentPays: money(row["Government Pays", default: ""])
                )
            )
        }
        if !unmatched.isEmpty {
            warnings.append("Rates for unknown enrollment codes: \(unmatched.sorted().joined(separator: ", ")).")
        }
    }

    private static func attachBenefits(_ table: XLSXTable, to drafts: inout [String: Draft], warnings: inout [String]) {
        for row in table.rows {
            let key = planKey(planCode: row["Plan Code", default: ""], optionName: row["Plan Option Name", default: ""])
            guard drafts[key] != nil else {
                warnings.append("Benefits for unknown plan \(row["Plan Code", default: ""]) \(row["Plan Option Name", default: ""]).")
                continue
            }
            let values = row.filter { !$0.value.isEmpty }
            switch row["In-network/out-of-network", default: ""].normalizedKey {
            case "in-network": drafts[key]?.inNetwork = values
            case "out-of-network": drafts[key]?.outOfNetwork = values
            default: warnings.append("Unknown network value in benefits for \(key).")
            }
        }
    }

    private static func attachServiceArea(
        _ table: XLSXTable,
        to drafts: inout [String: Draft],
        keyByDigitSet: [String: String],
        warnings: inout [String]
    ) {
        var unmatched = Set<String>()
        for row in table.rows {
            let planCode = row["Plan Code", default: ""]
            let digits = integerText(row["Enrollment Code", default: ""])
            let lookup = digitSetKey(planCode: planCode, digits: digits)
            guard let key = keyByDigitSet[lookup] else {
                unmatched.insert("\(planCode) \(digits)")
                continue
            }
            let zips = row["ZIP code", default: ""]
                .split(whereSeparator: { $0 == "," || $0.isWhitespace })
                .map(String.init)
            drafts[key]?.serviceArea.append(
                ServiceAreaRule(
                    nationwide: yes(row["Nationwide (Y/N)"]),
                    state: row["State code", default: ""].uppercased(),
                    statewide: yes(row["Statewide (Y/N)"]),
                    countyName: row["County", default: ""],
                    countyFIPS: Int(integerText(row["County FIPS", default: ""])),
                    countywide: yes(row["Countywide (Y/N)"]),
                    zipCodes: zips
                )
            )
        }
        if !unmatched.isEmpty {
            warnings.append("Service area rows for unknown plans: \(unmatched.sorted().joined(separator: ", ")).")
        }
    }

    // MARK: - Helpers

    private static func require(_ table: XLSXTable, _ file: String, _ columns: [String]) throws {
        let missing = columns.filter { !table.headers.contains($0) }
        if !missing.isEmpty { throw BuildError.missingColumns(file: file, columns: missing) }
    }

    /// The service area file names an option by plan code plus its enrollment-code digits, e.g. "132".
    static func digitSetKey(planCode: String, codes: [String]) -> String {
        digitSetKey(planCode: planCode, digits: String(codes.compactMap(\.last)))
    }

    static func digitSetKey(planCode: String, digits: String) -> String {
        "\(planCode.normalizedKey)|\(String(digits.sorted()))"
    }

    /// "5" → "5", "5.0" → "5" (Excel numbers may come back as decimals).
    static func integerText(_ text: String) -> String {
        if let value = Double(text), value == value.rounded() { return String(Int(value)) }
        return text
    }

    /// "1,192.55" or "$387.54" → 387.54, rounded to cents. Empty → nil.
    static func money(_ text: String) -> Decimal? {
        let cleaned = text.filter { $0.isNumber || $0 == "." || $0 == "-" }
        guard !cleaned.isEmpty, let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        var input = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &input, 2, .plain)
        return rounded
    }

    private static func yes(_ text: String?) -> Bool {
        text?.trimmingCharacters(in: .whitespaces).uppercased() == "Y"
    }

    private struct Draft {
        let key: String
        let planCode: String
        let optionName: String
        let row: [String: String]
        var enrollmentCodes = EnrollmentCodes()
        var rates: [PlanRate] = []
        var inNetwork: [String: String] = [:]
        var outOfNetwork: [String: String] = [:]
        var serviceArea: [ServiceAreaRule] = []

        init(key: String, planCode: String, optionName: String, row: [String: String]) {
            self.key = key
            self.planCode = planCode
            self.optionName = optionName.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            self.row = row
        }

        var displayName: String { "\(row["Carrier Name", default: planCode]) — \(optionName)" }

        var plan: CatalogPlan {
            CatalogPlan(
                key: key,
                planCode: planCode,
                optionName: optionName,
                carrierName: row["Carrier Name", default: ""],
                planName: row["Plan Code Name", default: ""],
                networkType: row["Network Type", default: ""],
                optionType: row["Plan Option Type", default: ""],
                brochureNumber: row["Brochure Number", default: ""],
                brochureName: row["Brochure Name", default: ""],
                drugListIDs: row["Drug List IDs", default: ""],
                phone: row["Phone Number", default: ""],
                carrierURL: row["Carrier URL", default: ""],
                sbcURL: row["SBC URL", default: ""],
                providerDirectoryURL: row["Provider Directory URL", default: ""],
                formularyURL: row["Plan Formulary URL", default: ""],
                enrollmentCodes: enrollmentCodes,
                rates: rates,
                inNetwork: inNetwork,
                outOfNetwork: outOfNetwork,
                serviceArea: serviceArea
            )
        }
    }
}
