import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Household", systemImage: "house") {
                HouseholdSettingsView()
            }
            Tab("Family", systemImage: "person.3") {
                FamilySettingsView()
            }
            Tab("Doctors", systemImage: "stethoscope") {
                DoctorsSettingsView()
            }
            Tab("Medications", systemImage: "pills") {
                MedicationsSettingsView()
            }
            Tab("Usage", systemImage: "chart.bar") {
                UsageSettingsView()
            }
            Tab("AI", systemImage: "sparkles") {
                AISettingsView()
            }
            Tab("Search", systemImage: "magnifyingglass") {
                SearchToolsSettingsView()
            }
        }
        .frame(width: 680, height: 560)
    }
}
