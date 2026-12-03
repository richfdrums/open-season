import SwiftData
import SwiftUI

struct UsageSettingsView: View {
    @Query private var households: [Household]

    var body: some View {
        if let household = households.first {
            UsageForm(household: household)
        } else {
            ContentUnavailableView("No Household", systemImage: "house")
        }
    }
}

private struct UsageForm: View {
    @Bindable var household: Household

    var body: some View {
        Form {
            Section {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text("Service").fontWeight(.semibold)
                        Text("Low use").fontWeight(.semibold)
                        Text("Expected").fontWeight(.semibold)
                        Text("Cost per visit").fontWeight(.semibold)
                    }
                    Divider()
                    ForEach(CareService.allCases) { service in
                        GridRow {
                            Text(service.displayName)
                            Stepper("\(household.usage[service].lowVisits)",
                                    value: binding(service, \.lowVisits), in: 0...200)
                            Stepper("\(household.usage[service].expectedVisits)",
                                    value: binding(service, \.expectedVisits), in: 0...200)
                            TextField("", value: binding(service, \.allowedCost), format: .currency(code: "USD"))
                                .frame(width: 90)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            } header: {
                Text("Yearly visits for the whole household")
            } footer: {
                Text("“Cost per visit” is what the plan pays a provider. It only matters for plans with coinsurance or a deductible. Changes apply to new reports.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Reset to Defaults") { household.usage = .defaults }
            }
        }
        .formStyle(.grouped)
    }

    private func binding<Value>(
        _ service: CareService,
        _ keyPath: WritableKeyPath<UsageAssumptions.ServiceAssumption, Value>
    ) -> Binding<Value> {
        Binding(
            get: { household.usage[service][keyPath: keyPath] },
            set: { value in
                var usage = household.usage
                usage[service][keyPath: keyPath] = value
                household.usage = usage
            }
        )
    }
}
