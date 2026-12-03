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
            Section {
                TextField("Current plan", text: $household.currentPlanName)
            } header: {
                Text("Current plan (the baseline for comparisons)")
            } footer: {
                Text("You'll pick this from the plan catalog once it exists (build step 2).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
