import SwiftData
import SwiftUI

/// Read-only summary of the global inputs. Editing happens in Settings.
struct HouseholdOverviewView: View {
    @Environment(CatalogStore.self) private var store
    @Query private var households: [Household]
    @Query(sort: \FamilyMember.sortOrder) private var members: [FamilyMember]
    @Query(sort: \Doctor.name) private var doctors: [Doctor]
    @Query(sort: \Medication.name) private var medications: [Medication]

    var body: some View {
        Form {
            if let household = households.first {
                Section("Coverage") {
                    LabeledContent("ZIP code", value: household.zipCode)
                    LabeledContent(
                        "County",
                        value: household.countyName.isEmpty
                            ? "Not set"
                            : "\(household.countyName), \(household.stateCode)"
                    )
                    LabeledContent("Enrollment type", value: household.enrollmentType.displayName)
                    LabeledContent(
                        "Current plan",
                        value: store.catalog?.plan(withKey: household.currentPlanKey)?.displayName
                            ?? household.currentPlanName
                    )
                }
                if household.annualIncome > 0 || !household.marketplaceCurrentPlanKey.isEmpty {
                    Section("Virginia's Insurance Marketplace") {
                        LabeledContent("Expected income", value: household.annualIncome > 0
                                       ? Money.format(Decimal(household.annualIncome)) : "Not set")
                        LabeledContent(
                            "Current marketplace plan",
                            value: store.marketplaceCatalog?.plan(withKey: household.marketplaceCurrentPlanKey)?.displayName ?? "None"
                        )
                    }
                }
            }

            Section("Family") {
                ForEach(members) { member in
                    LabeledContent(member.name) {
                        Text("\(member.relationship.displayName), \(member.age(in: CalendarYear.current))")
                    }
                }
            }

            Section("Doctors") {
                if doctors.isEmpty {
                    Text("No doctors yet.").foregroundStyle(.secondary)
                }
                ForEach(doctors) { doctor in
                    LabeledContent(doctor.name, value: doctor.specialty)
                }
            }

            Section("Medications") {
                if medications.isEmpty {
                    Text("No medications yet.").foregroundStyle(.secondary)
                }
                ForEach(medications) { medication in
                    LabeledContent(medication.name, value: PeopleList.names(medication.patients))
                }
            }

            Section {
                SettingsLink {
                    Label("Edit in Settings…", systemImage: "gearshape")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Household")
    }
}

enum PeopleList {
    /// "Dana, Riley" in family order, or "—" if empty.
    static func names(_ people: [FamilyMember]) -> String {
        let names = people.sorted { $0.sortOrder < $1.sortOrder }.map(\.name)
        return names.isEmpty ? "—" : names.formatted(.list(type: .and, width: .narrow))
    }
}
