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

    var body: some View {
        Form {
            Section {
                Picker("Insurance program", selection: $household.market) {
                    ForEach(Market.allCases) { market in
                        Text(market.displayName).tag(market)
                    }
                }
            } footer: {
                Text(household.market == .fehb
                     ? "Plans and premiums come from OPM's FEHB data."
                     : "Plans, premiums and savings come from Virginia's Insurance Marketplace (marketplace.virginia.gov).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if household.market == .virginia {
                MarketplaceHouseholdSections(household: household)
            } else {
                fehbSections
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var fehbSections: some View {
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

            if let catalog = store.catalog {
                locationSection(catalog)
                currentPlanSection(catalog)
            } else {
                Section("Current plan") {
                    TextField("Current plan", text: $household.currentPlanName)
                    Text("Loading the plan catalog…").font(.caption).foregroundStyle(.secondary)
                }
            }
    }

    private func locationSection(_ catalog: PlanCatalog) -> some View {
        let states = Set(catalog.states + [household.stateCode]).filter { !$0.isEmpty }.sorted()
        let counties = catalog.counties(in: household.stateCode)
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
            Text("Current plan (the baseline for comparisons)")
        } footer: {
            Text("\(available.count) plans are offered where you live.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Household settings for Virginia's Insurance Marketplace: where the family lives, its income,
/// and its current plan.
private struct MarketplaceHouseholdSections: View {
    @Bindable var household: Household
    @Environment(CatalogStore.self) private var store

    @State private var counties: [MarketplaceCounty] = []
    @State private var countyMessage: String?

    var body: some View {
        Section {
            TextField("ZIP code", text: $household.zipCode)
            if !ZIPCode.isValid(household.zipCode) {
                Text("Enter a 5-digit ZIP code.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Picker("County", selection: $household.countyFIPS) {
                Text("Choose…").tag(0)
                ForEach(countyOptions) { county in
                    Text(county.name).tag(county.fips)
                }
            }
            .onChange(of: household.countyFIPS) { _, fips in
                household.stateCode = "VA"
                household.countyName = countyOptions.first { $0.fips == fips }?.name ?? ""
            }
            if let countyMessage {
                Text(countyMessage).font(.caption).foregroundStyle(.secondary)
            }
            TextField("Expected household income", value: $household.annualIncome,
                      format: .currency(code: "USD").precision(.fractionLength(0)))
        } header: {
            Text("Coverage")
        } footer: {
            Text("Income is your best estimate of the household's modified adjusted gross income for \(String(VirginiaMarketplace.coverageYear)). "
                 + "Savings depend on it. To get plans, the app sends the marketplace your ZIP code, county, income, each "
                 + "person's relationship and birth year, and the doctors you matched in Settings → Doctors. No names, and "
                 + "income never goes to an AI model.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: household.zipCode) { await lookUpCounties() }

        Section {
            if let catalog = store.marketplaceCatalog {
                Picker("Current plan", selection: $household.currentPlanKey) {
                    Text("None").tag("")
                    ForEach(catalog.plans) { plan in
                        Text(plan.displayName).tag(plan.key)
                    }
                    if !household.currentPlanKey.isEmpty, catalog.plan(withKey: household.currentPlanKey) == nil {
                        Text(household.currentPlanName.isEmpty ? "Not in the latest plans" : household.currentPlanName)
                            .tag(household.currentPlanKey)
                    }
                }
                .onChange(of: household.currentPlanKey) { _, key in
                    if let plan = catalog.plan(withKey: key) { household.setCurrentPlan(plan) }
                }
            } else {
                Text("Get plans in the Plan Catalog first, then choose your current plan here.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Current plan (the baseline for comparisons)")
        } footer: {
            Text("Choose None if you're new to the marketplace: reports then compare the plans you pick.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The marketplace's counties for the ZIP code, plus the saved county while they load.
    private var countyOptions: [MarketplaceCounty] {
        guard household.countyFIPS > 0, !counties.contains(where: { $0.fips == household.countyFIPS }) else { return counties }
        return counties + [MarketplaceCounty(fips: household.countyFIPS, name: household.countyName.isEmpty ? "County \(household.countyFIPS)" : household.countyName)]
    }

    private func lookUpCounties() async {
        let zip = household.zipCode
        guard ZIPCode.isValid(zip) else {
            counties = []
            countyMessage = nil
            return
        }
        countyMessage = "Looking up counties for \(zip)…"
        do {
            let found = try await store.marketplaceClient.counties(zip: zip)
            guard zip == household.zipCode else { return }
            counties = found
            countyMessage = nil
            if !found.contains(where: { $0.fips == household.countyFIPS }) {
                household.countyFIPS = found.count == 1 ? found[0].fips : 0
                household.countyName = found.count == 1 ? found[0].name : ""
                household.stateCode = "VA"
            }
        } catch {
            guard !Task.isCancelled else { return }
            counties = []
            countyMessage = error.localizedDescription
        }
    }
}
