import SwiftData
import SwiftUI

/// One table row, with sortable values precomputed.
struct PlanRow: Identifiable, Hashable {
    let plan: CatalogPlan
    let isCurrent: Bool
    let isAvailable: Bool
    /// The household's premium per payment period (biweekly for FEHB, monthly for the marketplace).
    let perPeriod: Decimal?
    let annual: Decimal?
    let deductible: String
    let outOfPocketMax: String

    var id: String { plan.key }
    var name: String { plan.displayName }
    var kind: String { plan.kindDescription }

    /// Plans without a rate sort last.
    var annualSortValue: Decimal { annual ?? Decimal.greatestFiniteMagnitude }
    var currentSortValue: Int { isCurrent ? 0 : 1 }
}

struct PlanCatalogView: View {
    @Environment(CatalogStore.self) private var store
    @Query private var households: [Household]
    @Query(sort: \FamilyMember.sortOrder) private var members: [FamilyMember]
    @Query private var doctors: [Doctor]

    @State private var showAllPlans = false
    @State private var searchText = ""
    @State private var selection: PlanRow.ID?
    @State private var sortOrder = [KeyPathComparator(\PlanRow.annualSortValue)]
    @State private var showInspector = true
    @State private var fetchProblem: String?

    private var household: Household? { households.first }
    private var market: Market { household?.market ?? .fehb }

    var body: some View {
        Group {
            if let household, let catalog = store.catalog(for: market) {
                catalogTable(catalog, household: household)
            } else if market == .virginia {
                marketplaceEmptyState
            } else if case .failed(let message) = store.status {
                ContentUnavailableView("Plan Catalog Unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
            } else {
                ProgressView("Loading OPM plan data…")
            }
        }
        .navigationTitle("Plan Catalog")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Program", selection: Binding(get: { market }, set: { household?.market = $0 })) {
                    ForEach(Market.allCases) { Text($0.pickerLabel).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Which program's plans to show")
            }
            if market == .fehb {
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
            } else {
                ToolbarItem {
                    Button {
                        fetchMarketplacePlans()
                    } label: {
                        if store.marketplaceStatus == .refreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Get Plans from the Marketplace", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(store.marketplaceStatus == .refreshing)
                    .help("Get every plan for your household from Virginia's Insurance Marketplace")
                }
            }
            ToolbarItem {
                Toggle("Details", systemImage: "sidebar.right", isOn: $showInspector)
            }
        }
    }

    // MARK: - Marketplace

    private var marketplaceEmptyState: some View {
        ContentUnavailableView {
            Label("No Plans Yet", systemImage: "list.bullet.rectangle")
        } description: {
            VStack(spacing: 8) {
                Text("Get every plan for your household from Virginia's Insurance Marketplace, priced after savings, with your matched doctors' network status.")
                Text("The app sends your ZIP code, county, income, each person's relationship and birth year, and your matched doctors. No names.")
                    .font(.caption)
                if let progress = store.marketplaceProgress {
                    Text(progress).foregroundStyle(.secondary)
                }
                if let problem = fetchProblem ?? failure(store.marketplaceStatus) {
                    Text(problem).foregroundStyle(.red)
                }
            }
        } actions: {
            Button("Get Plans") { fetchMarketplacePlans() }
                .buttonStyle(.borderedProminent)
                .disabled(store.marketplaceStatus == .refreshing)
        }
    }

    private func fetchMarketplacePlans() {
        guard let household else { return }
        do {
            let request = try MarketplaceRequest.make(household: household, members: members, doctors: doctors)
            fetchProblem = nil
            Task { await store.fetchMarketplacePlans(request) }
        } catch {
            fetchProblem = error.localizedDescription
        }
    }

    private func failure(_ status: CatalogStore.Status) -> String? {
        if case .failed(let message) = status { return message }
        return nil
    }

    /// Why the saved marketplace plans may not match the household's settings any more.
    private func staleReason(_ info: MarketplaceCatalogInfo, household: Household) -> String? {
        guard let current = try? MarketplaceRequest.make(household: household, members: members, doctors: doctors) else {
            return nil
        }
        guard current.fingerprint != info.request.fingerprint else { return nil }
        return "Your household, income or matched doctors changed since these plans were fetched. Get plans again to update prices and doctor networks."
    }

    // MARK: - Table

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
                TableColumn(market.premiumPeriod.capitalized, value: \.annualSortValue) { row in
                    Text(row.perPeriod.map(Money.format) ?? "—").monospacedDigit()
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
            if let info = catalog.marketplace {
                marketplaceFooter(catalog, info: info, household: household, count: rows.count)
            } else {
                footer(catalog, household: household, count: rows.count)
            }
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

    private func marketplaceFooter(_ catalog: PlanCatalog, info: MarketplaceCatalogInfo, household: Household, count: Int) -> some View {
        let savings = info.savings
        let credit = savings.monthlyTaxCredit.map { "after a tax credit of up to \(Money.format($0)) a month" }
            ?? "with no tax credit (the marketplace estimates none for this income)"
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("\(count) plans for \(info.request.householdDescription) in ZIP \(info.request.zipCode)")
                Text("· Monthly premiums are \(credit).")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if !savings.otherCoverageNotes.isEmpty {
                Label("The marketplace says \(savings.otherCoverageNotes.formatted(.list(type: .and))). Plan prices may not apply to them.",
                      systemImage: "info.circle")
                    .foregroundStyle(.orange)
            }
            if let stale = staleReason(info, household: household) {
                Label(stale, systemImage: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
            }
            if let progress = store.marketplaceProgress {
                Text(progress).foregroundStyle(.secondary)
            }
            Text(catalog.source.citation).foregroundStyle(.secondary)
            if let problem = fetchProblem ?? failure(store.marketplaceStatus) {
                Text(problem).foregroundStyle(.red)
            }
        }
        .font(.caption)
        .padding(8)
    }

    private func rows(for catalog: PlanCatalog, household: Household) -> [PlanRow] {
        let location = household.coverageLocation
        let type = household.enrollmentType
        let isMarketplace = catalog.marketplace != nil
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return catalog.plans
            .map { plan in
                let terms = plan.terms(for: type)
                return PlanRow(
                    plan: plan,
                    isCurrent: plan.key == household.currentPlanKey(for: plan.market),
                    // Marketplace plans were quoted for the household's own location.
                    isAvailable: isMarketplace || plan.isAvailable(at: location),
                    perPeriod: terms.premiumPerPeriod,
                    annual: terms.annualPremium,
                    deductible: terms.deductible ?? "—",
                    outOfPocketMax: terms.outOfPocketMax ?? "—"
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
