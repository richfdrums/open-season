import Foundation
import Testing
@testable import OpenSeason

// MARK: - Builder (synthetic tables)

struct PlanCatalogBuilderTests {
    static let planKeyHeaders = [
        "Carrier Name", "Plan Option Name", "Plan Code", "Plan Code Name", "Enrollment Code", "Enrollment Type",
        "Network Type", "Plan Option Type", "Drug List IDs", "Brochure Number", "Brochure Name", "Phone Number",
        "Carrier URL", "SBC URL", "Provider Directory URL", "Plan Formulary URL",
    ]
    static let rateHeaders = [
        "Plan Code", "Enrollment Code", "Rate Type", "Plan Code Option Type", "Enrollment Type", "Biweekly/Monthly",
        "Employee Pays", "Government Pays", "Plan Code Name",
    ]
    static let benefitHeaders = [
        "Plan Option Name", "Brochure Number", "Plan Code", "Plan Name", "In-network/out-of-network",
        "Annual deductible (Self & Family)", "Primary Care Office Visit", "Tier 1",
    ]
    static let serviceAreaHeaders = [
        "Option", "Plan Code", "Plan Name", "Enrollment Code", "Nationwide (Y/N)", "State code", "Statewide (Y/N)",
        "County", "County FIPS", "Countywide (Y/N)", "ZIP code",
    ]

    static func planKeyRow(_ code: String, _ option: String, _ enrollmentCode: String, _ type: String) -> [String: String] {
        [
            "Carrier Name": "Carrier \(code)", "Plan Option Name": option, "Plan Code": code,
            "Plan Code Name": "Plan \(code) \(option)", "Enrollment Code": enrollmentCode, "Enrollment Type": type,
            "Network Type": "HMO", "Plan Option Type": "Traditional", "Provider Directory URL": "www.example.com/find",
        ]
    }

    /// Plan code "JN" with two options, like OPM's Aetna Open Access.
    static func tables(extraRates: [[String: String]] = []) -> PlanCatalogBuilder.Tables {
        let planKey = XLSXTable(headers: planKeyHeaders, rows: [
            planKeyRow("JN", "High Option", "JN1", "Self"),
            planKeyRow("JN", "High Option", "JN2", "Self & Family"),
            planKeyRow("JN", "High Option", "JN3", "Self Plus One"),
            planKeyRow("JN", "Basic  Option", "JN4", "Self"),
            planKeyRow("JN", "Basic  Option", "JN5", "Self & Family"),
            planKeyRow("JN", "Basic  Option", "JN6", "Self Plus One"),
        ])
        let rates = XLSXTable(headers: rateHeaders, rows: [
            ["Plan Code": "JN", "Enrollment Code": "2", "Rate Type": "NP Active", "Enrollment Type": "Self & Family",
             "Biweekly/Monthly": "Biweekly", "Employee Pays": "300.10", "Government Pays": "800.00"],
            ["Plan Code": "JN", "Enrollment Code": "5.0", "Rate Type": "NP Active", "Enrollment Type": "Self & Family",
             "Biweekly/Monthly": "Biweekly", "Employee Pays": "1,200.5", "Government Pays": ""],
            ["Plan Code": "JN", "Enrollment Code": "5", "Rate Type": "Annuitant", "Enrollment Type": "Self & Family",
             "Biweekly/Monthly": "Monthly", "Employee Pays": "650.00", "Government Pays": "1733.33"],
        ] + extraRates)
        let benefits = XLSXTable(headers: benefitHeaders, rows: [
            ["Plan Option Name": "High Option", "Plan Code": "JN", "In-network/out-of-network": "In-network",
             "Annual deductible (Self & Family)": "None", "Primary Care Office Visit": "$20 Copayment", "Tier 1": ""],
            ["Plan Option Name": "High Option ", "Plan Code": "JN", "In-network/out-of-network": "Out-of-network",
             "Annual deductible (Self & Family)": "$1,000"],
            ["Plan Option Name": "Basic Option", "Plan Code": "JN", "In-network/out-of-network": "In-network",
             "Annual deductible (Self & Family)": "$500"],
        ])
        let serviceArea = XLSXTable(headers: serviceAreaHeaders, rows: [
            ["Plan Code": "JN", "Enrollment Code": "132", "Nationwide (Y/N)": "N", "State code": "VA",
             "Statewide (Y/N)": "N", "County": "FAIRFAX", "County FIPS": "51059", "Countywide (Y/N)": "Y"],
            ["Plan Code": "JN", "Enrollment Code": "465", "Nationwide (Y/N)": "N", "State code": "VA",
             "Statewide (Y/N)": "N", "County": "FAIRFAX", "County FIPS": "51059", "Countywide (Y/N)": "N",
             "ZIP code": "22102,22009, 22015"],
        ])
        return .init(planKey: planKey, rates: rates, benefits: benefits, serviceArea: serviceArea)
    }

    @Test func groupsOptionsAndEnrollmentCodes() throws {
        let (plans, warnings) = try PlanCatalogBuilder.build(Self.tables())
        #expect(warnings.isEmpty)
        #expect(plans.map(\.key) == ["jn|basic option", "jn|high option"])
        let high = try #require(plans.first { $0.key == "jn|high option" })
        #expect(high.enrollmentCodes == EnrollmentCodes(selfOnly: "JN1", selfPlusOne: "JN3", selfAndFamily: "JN2"))
        let basic = try #require(plans.first { $0.key == "jn|basic option" })
        #expect(basic.optionName == "Basic Option")
    }

    @Test func attachesRatesByEnrollmentCode() throws {
        let (plans, _) = try PlanCatalogBuilder.build(Self.tables())
        let high = try #require(plans.first { $0.key == "jn|high option" })
        let basic = try #require(plans.first { $0.key == "jn|basic option" })

        #expect(high.rate(for: .selfAndFamily)?.employeePays == Decimal(string: "300.10"))
        #expect(high.rate(for: .selfAndFamily)?.governmentPays == 800)
        #expect(high.annualEmployeePremium(for: .selfAndFamily) == Decimal(string: "7802.6"))
        #expect(basic.rate(for: .selfAndFamily)?.employeePays == Decimal(string: "1200.5"))
        #expect(basic.rate(for: .selfAndFamily)?.governmentPays == nil)
        #expect(basic.rate(for: .selfAndFamily, rateType: "Annuitant", frequency: .monthly)?.employeePays == 650)
        #expect(high.rate(for: .selfOnly) == nil)
    }

    @Test func attachesBenefitsByNormalizedOptionName() throws {
        let (plans, _) = try PlanCatalogBuilder.build(Self.tables())
        let high = try #require(plans.first { $0.key == "jn|high option" })
        #expect(high.benefits.deductible(for: .selfAndFamily) == "None")
        #expect(high.benefits.primaryCareVisit == "$20 Copayment")
        #expect(high.inNetwork["Tier 1"] == nil, "empty cells are dropped")
        #expect(high.outOfNetwork["Annual deductible (Self & Family)"] == "$1,000")
    }

    @Test func attachesServiceAreaByDigitSet() throws {
        let (plans, _) = try PlanCatalogBuilder.build(Self.tables())
        let high = try #require(plans.first { $0.key == "jn|high option" })
        let basic = try #require(plans.first { $0.key == "jn|basic option" })

        #expect(high.serviceArea.count == 1)
        #expect(high.serviceArea.first?.countywide == true)
        #expect(basic.serviceArea.first?.zipCodes == ["22102", "22009", "22015"])

        let mclean = CoverageLocation(zip: "22102", state: "VA", countyFIPS: 51059)
        let mcLean = CoverageLocation(zip: "22101", state: "VA", countyFIPS: 51059)
        #expect(high.isAvailable(at: mclean))
        #expect(high.isAvailable(at: mcLean))
        #expect(basic.isAvailable(at: mclean))
        #expect(!basic.isAvailable(at: mcLean))
    }

    @Test func reportsUnmatchedRows() throws {
        let stray = ["Plan Code": "ZZ", "Enrollment Code": "1", "Rate Type": "NP Active", "Enrollment Type": "Self",
                     "Biweekly/Monthly": "Biweekly", "Employee Pays": "1", "Government Pays": "1"]
        let (_, warnings) = try PlanCatalogBuilder.build(Self.tables(extraRates: [stray]))
        #expect(warnings.contains { $0.contains("ZZ1") })
    }

    @Test func rejectsChangedFormat() {
        var tables = Self.tables()
        tables.rates = XLSXTable(headers: ["Plan Code"], rows: [])
        #expect(throws: PlanCatalogBuilder.BuildError.self) { try PlanCatalogBuilder.build(tables) }
    }

    @Test func parsesMoney() {
        #expect(PlanCatalogBuilder.money("387.54") == Decimal(string: "387.54"))
        #expect(PlanCatalogBuilder.money("$1,192.55") == Decimal(string: "1192.55"))
        #expect(PlanCatalogBuilder.money("387.540000000001") == Decimal(string: "387.54"))
        #expect(PlanCatalogBuilder.money("") == nil)
        #expect(PlanCatalogBuilder.money("N/A") == nil)
    }
}

// MARK: - Service area rules

struct ServiceAreaRuleTests {
    let home = CoverageLocation(zip: "22102", state: "VA", countyFIPS: 51059)

    func rule(nationwide: Bool = false, state: String = "VA", statewide: Bool = false, fips: Int? = nil,
              countywide: Bool = false, zips: [String] = []) -> ServiceAreaRule {
        ServiceAreaRule(nationwide: nationwide, state: state, statewide: statewide, countyName: "",
                        countyFIPS: fips, countywide: countywide, zipCodes: zips)
    }

    @Test func nationwideCoversEverywhere() {
        #expect(rule(nationwide: true, state: "").covers(home))
    }

    @Test func statewideNeedsSameState() {
        #expect(rule(statewide: true).covers(home))
        #expect(!rule(state: "MD", statewide: true).covers(home))
        #expect(rule(state: "va", statewide: true).covers(home))
    }

    @Test func countywideNeedsSameCounty() {
        #expect(rule(fips: 51059, countywide: true).covers(home))
        #expect(!rule(fips: 51600, countywide: true).covers(home))
        #expect(!rule(fips: 51059, countywide: true).covers(CoverageLocation(zip: "22102", state: "VA", countyFIPS: nil)))
    }

    @Test func partialCountyUsesZIPList() {
        #expect(rule(fips: 51059, zips: ["22102"]).covers(home))
        #expect(!rule(fips: 51059, zips: ["22009"]).covers(home))
        // A ZIP match counts even if the county is not set.
        #expect(rule(fips: 51059, zips: ["22102"]).covers(CoverageLocation(zip: "22102", state: "VA", countyFIPS: nil)))
    }
}

// MARK: - Workbook reader and OPM links

struct XLSXAndSourceTests {
    @Test func columnLetters() {
        #expect(XLSXTableReader.columnIndex("A") == 0)
        #expect(XLSXTableReader.columnIndex("Z") == 25)
        #expect(XLSXTableReader.columnIndex("AA") == 26)
        #expect(XLSXTableReader.columnIndex("FO") == 170)
        #expect(XLSXTableReader.columnIndex("AB12") == 27)
    }

    @Test func parsesSharedStrings() throws {
        let xml = """
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="3">
          <si><t>Plain</t></si>
          <si><r><rPr><b/></rPr><t>Pat </t></r><r><t xml:space="preserve">Text</t></r><rPh><t>ignored</t></rPh></si>
          <si><t>A &amp; B</t></si>
        </sst>
        """
        #expect(try XLSXTableReader.parseSharedStrings(Data(xml.utf8), name: "t") == ["Plain", "Pat Text", "A & B"])
    }

    @Test func parsesSheetCellTypes() throws {
        let xml = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
          <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="inlineStr"><is><t>Inline</t></is></c></row>
          <row r="2"><c r="A2"><v>5</v></c><c r="B2" t="str"><f>A2</f><v>formula</v></c><c r="C2" t="s"><v>9</v></c></row>
          <row r="3"><c><v>x</v></c><c><v>y</v></c></row>
        </sheetData></worksheet>
        """
        let grid = try XLSXTableReader.parseSheet(Data(xml.utf8), sharedStrings: ["Header"], name: "t")
        #expect(grid == [[0: "Header", 2: "Inline"], [0: "5", 1: "formula", 2: ""], [0: "x", 1: "y"]])
    }

    @Test func resolvesFirstSheetPath() throws {
        let workbook = """
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="Data" sheetId="1" r:id="rId3"/><sheet name="Other" sheetId="2" r:id="rId1"/></sheets>
        </workbook>
        """
        let rels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="x" Target="worksheets/sheet2.xml"/>
          <Relationship Id="rId3" Type="x" Target="worksheets/sheet1.xml"/>
          <Relationship Id="rId9" Type="http://schemas.microsoft.com/office/2020/02/relationships/classificationlabels" Target="../docMetadata/LabelInfo.xml"/>
        </Relationships>
        """
        let path = try XLSXTableReader.firstSheetPath(workbook: Data(workbook.utf8), relationships: Data(rels.utf8), name: "t")
        #expect(path == "xl/worksheets/sheet1.xml")
    }

    @Test func sparseGridToTable() {
        let table = XLSXTableReader.table(fromGrid: [
            [0: "Name ", 2: "Value"],
            [0: "a", 2: " 1 "],
            [:],
            [1: "ignored", 2: "2"],
        ])
        #expect(table.headers == ["Name", "", "Value"])
        #expect(table.rows == [["Name": "a", "Value": "1"], ["Name": "", "Value": "2"]])
    }

    @Test func discoversCurrentLinks() throws {
        let html = """
        <a href="/healthcare-insurance/x/public-use-files/2027/fehb/2027-fehb-plan-key_101526.xlsx">Key</a>
        <a href="/healthcare-insurance/x/public-use-files/2027/fehb/2027-fehb-rates_092926.xlsx">Rates</a>
        <a href='/healthcare-insurance/x/public-use-files/2027/fehb/2027-fehb-payroll-rates_092926.xlsx'>Payroll</a>
        <a href="/healthcare-insurance/x/public-use-files/2027/fehb/2027-fehb-plan-benefits_12022026.xlsx">Benefits</a>
        <a href="/healthcare-insurance/x/public-use-files/2027/fehb/2027-fehb-service-area_100926.xlsx">SA</a>
        <a href="/healthcare-insurance/x/public-use-files/2027/pshb/2027-pshb-rates_100126.xlsx">PSHB</a>
        <a href="/healthcare-insurance/x/public-use-files/2026/fehb/2026-fehb-rates_092925.xlsx">Old</a>
        """
        let links = try OPMSource.discoverLinks(inHTML: html, baseURL: URL(string: "https://www.opm.gov/a/b/")!)
        #expect(links[.rates]?.absoluteString == "https://www.opm.gov/healthcare-insurance/x/public-use-files/2027/fehb/2027-fehb-rates_092926.xlsx")
        #expect(links[.benefits]?.lastPathComponent == "2027-fehb-plan-benefits_12022026.xlsx")
        #expect(links.count == 4)
    }

    @Test func missingLinksThrow() {
        #expect(throws: OPMSource.SourceError.self) {
            try OPMSource.discoverLinks(inHTML: "<a href=\"/2027/fehb/2027-fehb-rates_1.xlsx\">")
        }
    }

    @Test func webURLAddsScheme() {
        #expect("www.fepblue.org/provider".webURL?.absoluteString == "https://www.fepblue.org/provider")
        #expect("https://Aetna.com/dsepublic/#/fehbp".webURL?.host() == "Aetna.com")
        #expect("".webURL == nil)
        #expect("Not applicable".webURL == nil)
    }

    @Test func enrollmentLabels() {
        #expect(EnrollmentType(opmLabel: "Self") == .selfOnly)
        #expect(EnrollmentType(opmLabel: "Self Plus One") == .selfPlusOne)
        #expect(EnrollmentType(opmLabel: " Self & Family ") == .selfAndFamily)
        #expect(EnrollmentType(opmLabel: "Self and Family") == .selfAndFamily)
        #expect(EnrollmentType(opmLabel: "Family") == nil)
    }
}

// MARK: - Real OPM 2027 files bundled with the app

/// Imports the bundled files once and shares the result across tests.
actor BundledCatalog {
    static let shared = BundledCatalog()
    private var task: Task<PlanCatalog, Error>?

    func catalog() async throws -> PlanCatalog {
        if let task { return try await task.value }
        let task = Task { try await CatalogStore.importCatalog(from: OPMSource.bundledFiles(), origin: .bundled) }
        self.task = task
        return try await task.value
    }
}

struct BundledCatalogTests {
    let mclean = CoverageLocation(zip: "22102", state: "VA", countyFIPS: 51059)

    @Test func importsAllPlansCleanly() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        #expect(catalog.plans.count == 118)
        #expect(catalog.warnings.isEmpty, "\(catalog.warnings)")
        #expect(catalog.source.fileNames.count == 4)
    }

    @Test func fepBlueBasicMatchesOPM() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let basic = try #require(catalog.plan(withKey: DefaultHousehold.currentPlanKey))
        #expect(basic.carrierName == "Blue Cross and Blue Shield")
        #expect(basic.enrollmentCodes.selfAndFamily == "112")
        #expect(basic.rate(for: .selfAndFamily)?.employeePays == Decimal(string: "387.54"))
        #expect(basic.rate(for: .selfAndFamily)?.governmentPays == Decimal(string: "843.82"))
        #expect(basic.benefits.outOfPocketMaximum(for: .selfAndFamily) == "$17,000")
        #expect(basic.benefits.primaryCareVisit == "$35 Copayment")
        #expect(basic.benefits.drugTiers.count == 6)
        #expect(basic.isNationwide)
        #expect(basic.isAvailable(at: mclean))
    }

    @Test func regionalAvailabilityInAnnandale() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let available = Set(catalog.plansAvailable(at: mclean).map(\.carrierName))
        #expect(available.contains("Kaiser Permanente - Mid-Atlantic States") || available.contains { $0.contains("Kaiser") })
        #expect(available.contains { $0.contains("CareFirst") })
        let california = catalog.plans.filter { $0.carrierName.contains("Southern California") }
        #expect(!california.isEmpty)
        #expect(california.allSatisfy { !$0.isAvailable(at: mclean) })
    }

    @Test func fairfaxCountyIsListed() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        #expect(catalog.counties(in: "VA").contains { $0.fips == 51059 })
        #expect(catalog.states.contains("VA"))
    }

    @Test func cacheRoundTrips() async throws {
        let catalog = try await BundledCatalog.shared.catalog()
        let url = URL.temporaryDirectory.appending(path: "catalog-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try CatalogStore.writeCache(catalog, to: url)
        let loaded = try #require(CatalogStore.readCache(at: url))
        #expect(loaded.plans == catalog.plans)
        #expect(loaded.source == catalog.source)
    }
}
