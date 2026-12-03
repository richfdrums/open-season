import SwiftData
import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case reports
    case plans
    case household

    var id: String { rawValue }
}

struct ContentView: View {
    @State private var selection: SidebarItem? = .reports

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Compare") {
                    Label("Reports", systemImage: "doc.text.magnifyingglass")
                        .tag(SidebarItem.reports)
                    Label("Plan Catalog", systemImage: "list.bullet.rectangle")
                        .tag(SidebarItem.plans)
                }
                Section("Household") {
                    Label("Overview", systemImage: "house")
                        .tag(SidebarItem.household)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } detail: {
            switch selection {
            case .reports, nil:
                ContentUnavailableView(
                    "No Reports Yet",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Comparison reports come in build step 3.")
                )
            case .plans:
                ContentUnavailableView(
                    "Plan Catalog",
                    systemImage: "list.bullet.rectangle",
                    description: Text("OPM plan data import comes in build step 2.")
                )
            case .household:
                HouseholdOverviewView()
            }
        }
    }
}
