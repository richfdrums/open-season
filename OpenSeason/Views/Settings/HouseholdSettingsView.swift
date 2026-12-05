import SwiftData
import SwiftUI

struct HouseholdSettingsView: View {
    @Query private var households: [Household]

    var body: some View {
        if let household = households.first {
            HouseholdForm(household: household)
        } else {
            ContentUnavailableView("No Household", systemImage: "house")
        }
    }
}

private struct HouseholdForm: View {
    @Bindable var household: Household
    @Environment(CatalogStore.self) private var store

    /// Virginia counties for the ZIP code, from the marketplace. The OPM list can miss some.
    @State private var marketplaceCounties: [MarketplaceCounty] = []

    var body: some View {
        Form {
            Section("Coverage") {
                TextField("ZIP code", text: $household.zipCode)
                if !ZIPCode.isValid(household.zipCode) {
                    Text("Enter a 5-digit ZIP code.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Picker("Enrollment type", selection: $household.enrollmentType) {
                    ForEach(EnrollmentType.allCases) { type in
                        Text(type.displayName).tag(type)
                    }
                }
            }
            .task(id: household.zipCode) { await lookUpMarketplaceCounties() }

            if let catalog = store.catalog {
                locationSection(catalog)
                currentPlanSection(catalog)
            } else {
                Section("Current plan") {
                    TextField("Current plan", text: $household.currentPlanName)
                    Text("Loading the plan catalog…").font(.caption).foregroundStyle(.secondary)
                }
            }

            MarketplaceHouseholdSection(household: household)
        }
        .formStyle(.grouped)
    }

    private func locationSection(_ catalog: PlanCatalog) -> some View {
        let states = Set(catalog.states + [household.stateCode]).filter { !$0.isEmpty }.sorted()
        let counties = countyOptions(catalog)
        return Section {
            Picker("State", selection: $household.stateCode) {
                Text("Choose…").tag("")
                ForEach(states, id: \.self) { Text($0).tag($0) }
            }
            .onChange(of: household.stateCode) { _, _ in
                household.countyFIPS = 0
                household.countyName = ""
            }
            Picker("County", selection: $household.countyFIPS) {
                Text("Not listed").tag(0)
                ForEach(counties) { county in
                    Text(county.name).tag(county.fips)
                }
            }
            .onChange(of: household.countyFIPS) { _, fips in
                household.countyName = counties.first { $0.fips == fips }?.name ?? ""
            }
        } header: {
            Text("Location")
        } footer: {
            Text("Regional plans (HMOs) are offered by state, county, or ZIP code. Pick “Not listed” if your county isn't in the list: only nationwide and statewide plans serve it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// OPM's counties for the state, plus the marketplace's counties for a Virginia ZIP code.
    private func countyOptions(_ catalog: PlanCatalog) -> [CountyOption] {
        var counties = catalog.counties(in: household.stateCode)
        if household.stateCode == "VA" {
            for county in marketplaceCounties where !counties.contains(where: { $0.fips == county.fips }) {
                counties.append(CountyOption(fips: county.fips, name: county.name, state: "VA"))
            }
        }
        // A county set from the marketplace earlier may not be in OPM's list.
        if household.countyFIPS > 0, !household.countyName.isEmpty, !counties.contains(where: { $0.fips == household.countyFIPS }) {
            counties.append(CountyOption(fips: household.countyFIPS, name: household.countyName, state: household.stateCode))
        }
        return counties.sorted { $0.name < $1.name }
    }

    /// Fills in a Virginia ZIP code's county when it isn't set yet (asking the marketplace only then).
    /// Other states' ZIP codes are ignored.
    private func lookUpMarketplaceCounties() async {
        let zip = household.zipCode
        guard ZIPCode.isValid(zip), household.countyFIPS == 0, ["", "VA"].contains(household.stateCode) else {
            marketplaceCounties = []
            return
        }
        guard let found = try? await store.marketplaceClient.counties(zip: zip), zip == household.zipCode else {
            if !Task.isCancelled { marketplaceCounties = [] }
            return
        }
        marketplaceCounties = found
        if household.countyFIPS == 0, found.count == 1 {
            household.stateCode = "VA"
            household.countyFIPS = found[0].fips
            household.countyName = found[0].name
        }
    }

    private func currentPlanSection(_ catalog: PlanCatalog) -> some View {
        let available = catalog.plansAvailable(at: household.coverageLocation)
        let current = catalog.plan(withKey: household.currentPlanKey)
        let options = (available + [current].compactMap(\.self))
            .reduce(into: [String: CatalogPlan]()) { $0[$1.key] = $1 }
            .values
            .sorted { $0.displayName < $1.displayName }
        return Section {
            Picker("Current plan", selection: $household.currentPlanKey) {
                Text("Not chosen").tag("")
                ForEach(options) { plan in
                    Text(plan.displayName).tag(plan.key)
                }
            }
            .onChange(of: household.currentPlanKey) { _, key in
                if let plan = catalog.plan(withKey: key) { household.setCurrentPlan(plan) }
            }
        } header: {
            Text("Current FEHB plan (the baseline for comparisons)")
        } footer: {
            Text("\(available.count) plans are offered where you live.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Details only marketplace reports need: income, and the current marketplace plan if there is one.
private struct MarketplaceHouseholdSection: View {
    @Bindable var household: Household
    @Environment(CatalogStore.self) private var store

    var body: some View {
        Section {
            TextField("Expected household income", value: $household.annualIncome,
                      format: .currency(code: "USD").precision(.fractionLength(0)))
            if let catalog = store.marketplaceCatalog {
                Picker("Current marketplace plan", selection: $household.marketplaceCurrentPlanKey) {
                    Text("None").tag("")
                    ForEach(catalog.plans) { plan in
                        Text(plan.displayName).tag(plan.key)
                    }
                    if !household.marketplaceCurrentPlanKey.isEmpty,
                       catalog.plan(withKey: household.marketplaceCurrentPlanKey) == nil {
                        Text("Not in the latest plans").tag(household.marketplaceCurrentPlanKey)
                    }
                }
            }
            if household.stateCode != "VA" || household.countyFIPS == 0 {
                Text("Marketplace plans need a Virginia ZIP code and county (above).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Virginia's Insurance Marketplace (optional)")
        } footer: {
            Text("Only needed for marketplace reports. Income is your best estimate of the household's modified adjusted "
                 + "gross income for \(String(VirginiaMarketplace.coverageYear)); savings depend on it. To get plans, the app "
                 + "sends the marketplace your ZIP code, county, income, each person's relationship and birth year, and the "
                 + "doctors you matched in Settings → Doctors. No names, and income never goes to an AI model.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
