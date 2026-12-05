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
        .formStyle(.grouped)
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
