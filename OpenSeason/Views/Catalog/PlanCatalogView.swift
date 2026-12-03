import SwiftData
import SwiftUI

/// One table row, with sortable values precomputed.
struct PlanRow: Identifiable, Hashable {
    let plan: CatalogPlan
    let isCurrent: Bool
    let isAvailable: Bool
    let biweekly: Decimal?
    let annual: Decimal?

    var id: String { plan.key }
    var name: String { plan.displayName }
    var kind: String { "\(plan.networkType) · \(plan.optionType)" }
    var deductible: String { plan.benefits.deductible(for: enrollmentType) ?? "—" }
    var outOfPocketMax: String { plan.benefits.outOfPocketMaximum(for: enrollmentType) ?? "—" }
    let enrollmentType: EnrollmentType

    /// Plans without a rate sort last.
    var annualSortValue: Decimal { annual ?? Decimal.greatestFiniteMagnitude }
    var currentSortValue: Int { isCurrent ? 0 : 1 }
}

struct PlanCatalogView: View {
    @Environment(CatalogStore.self) private var store
    @Query private var households: [Household]

    @State private var showAllPlans = false
    @State private var searchText = ""
    @State private var selection: PlanRow.ID?
    @State private var sortOrder = [KeyPathComparator(\PlanRow.annualSortValue)]
    @State private var showInspector = true

    private var household: Household? { households.first }

    var body: some View {
        Group {
            if let catalog = store.catalog, let household {
                catalogTable(catalog, household: household)
            } else if case .failed(let message) = store.status {
                ContentUnavailableView("Plan Catalog Unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
            } else {
                ProgressView("Loading OPM plan data…")
            }
        }
        .navigationTitle("Plan Catalog")
        .toolbar {
            ToolbarItem {
                Toggle("All Plans", systemImage: "globe", isOn: $showAllPlans)
                    .help("Show plans outside your area too")
            }
            ToolbarItem {
                Button {
                    Task { await store.refreshFromOPM() }
                } label: {
                    if store.status == .refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh from OPM", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(store.isBusy)
                .help("Download the latest plan data from OPM")
            }
            ToolbarItem {
                Toggle("Details", systemImage: "sidebar.right", isOn: $showInspector)
            }
        }
    }

    private func catalogTable(_ catalog: PlanCatalog, household: Household) -> some View {
        let rows = rows(for: catalog, household: household)
        let selected = rows.first { $0.id == selection }
        return VStack(spacing: 0) {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("", value: \.currentSortValue) { row in
                    if row.isCurrent {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).help("Your current plan")
                    }
                }
                .width(18)
                TableColumn("Plan", value: \.name) { row in
                    Text(row.name)
                        .foregroundStyle(row.isAvailable ? .primary : .secondary)
                }
                .width(min: 220, ideal: 320)
                TableColumn("Type", value: \.kind)
                    .width(min: 90, ideal: 120)
                TableColumn("Biweekly", value: \.annualSortValue) { row in
                    Text(row.biweekly.map(Money.format) ?? "—").monospacedDigit()
                }
                .width(min: 70, ideal: 80)
                TableColumn("Annual", value: \.annualSortValue) { row in
                    Text(row.annual.map(Money.format) ?? "—").monospacedDigit()
                }
                .width(min: 80, ideal: 90)
                TableColumn("Deductible", value: \.deductible)
                    .width(min: 70, ideal: 90)
                TableColumn("OOP Max", value: \.outOfPocketMax)
                    .width(min: 70, ideal: 90)
            }
            .searchable(text: $searchText, prompt: "Search plans")
            Divider()
            footer(catalog, household: household, count: rows.count)
        }
        .inspector(isPresented: $showInspector) {
            Group {
                if let selected {
                    PlanDetailView(plan: selected.plan, household: household, isAvailable: selected.isAvailable)
                } else {
                    ContentUnavailableView("Select a Plan", systemImage: "list.bullet.rectangle")
                }
            }
            .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
    }

    private func footer(_ catalog: PlanCatalog, household: Household, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(showAllPlans
                    ? "\(count) plans nationwide"
                    : "\(count) plans available in \(household.zipCode)")
                Text("· Premiums are your biweekly share, \(household.enrollmentType.displayName), non-postal employee.")
                    .foregroundStyle(.secondary)
                Spacer()
                if !catalog.warnings.isEmpty {
                    Label("\(catalog.warnings.count) data warnings", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .help(catalog.warnings.joined(separator: "\n"))
                }
            }
            Text(catalog.source.citation).foregroundStyle(.secondary)
            if case .failed(let message) = store.status {
                Text(message).foregroundStyle(.red)
            }
        }
        .font(.caption)
        .padding(8)
    }

    private func rows(for catalog: PlanCatalog, household: Household) -> [PlanRow] {
        let location = household.coverageLocation
        let type = household.enrollmentType
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return catalog.plans
            .map { plan in
                PlanRow(
                    plan: plan,
                    isCurrent: plan.key == household.currentPlanKey,
                    isAvailable: plan.isAvailable(at: location),
                    biweekly: plan.rate(for: type)?.employeePays,
                    annual: plan.annualEmployeePremium(for: type),
                    enrollmentType: type
                )
            }
            .filter { showAllPlans || $0.isAvailable || $0.isCurrent }
            .filter { query.isEmpty || "\($0.name) \($0.plan.planName) \($0.plan.planCode)".lowercased().contains(query) }
            .sorted(using: sortOrder)
    }
}

enum Money {
    static func format(_ value: Decimal) -> String {
        value.formatted(.currency(code: "USD"))
    }
}

extension String {
    /// A web URL from OPM text, which sometimes omits the scheme ("www.fepblue.org/provider").
    var webURL: URL? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let withScheme = text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://")
            ? text : "https://\(text)"
        guard let url = URL(string: withScheme), url.host() != nil else { return nil }
        return url
    }
}
