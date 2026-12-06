import SwiftData
import SwiftUI

struct NewReportSheet: View {
    static let maxComparisons = 4

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(CatalogStore.self) private var store
    @Query private var households: [Household]
    @Query(sort: \FamilyMember.sortOrder) private var members: [FamilyMember]
    @Query private var doctors: [Doctor]
    @Query private var medications: [Medication]

    let onCreate: (ComparisonReport) -> Void

    /// What a marketplace report compares against.
    private enum Baseline: Hashable {
        case currentMarketplacePlan
        case currentFEHBPlan
        case none
    }

    /// Nil until chosen: starts from the program last used.
    @State private var chosenMarket: Market?
    @State private var title = NewReportSheet.defaultTitle(for: .fehb)
    @State private var selectedKeys: [String] = []
    @State private var searchText = ""
    @State private var errorMessage: String?
    /// Nil until chosen: the current marketplace plan if there is one, else the current FEHB plan.
    @State private var chosenBaseline: Baseline?
    /// Nil until chosen: off when an FEHB plan is in the report, on otherwise.
    @State private var chosenTaxCredit: Bool?

    private var market: Market { chosenMarket ?? households.first?.market ?? .fehb }

    static func defaultTitle(for market: Market) -> String {
        let kind = market == .fehb ? "Plan Comparison" : "Marketplace Comparison"
        return "\(OPMSource.planYear) \(kind) — \(Date.now.formatted(date: .abbreviated, time: .omitted))"
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Program", selection: Binding(get: { market }, set: { select($0) })) {
                ForEach(Market.allCases) { Text($0.pickerLabel).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top])

            if let household = households.first, let catalog = store.catalog(for: market) {
                content(catalog: catalog, household: household)
            } else if market == .virginia {
                ContentUnavailableView("No Marketplace Plans Yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Get your plans from the marketplace in the Plan Catalog first."))
                EditorButtons(canSave: false, saveTitle: "Create Report", onCancel: { dismiss() }, onSave: {})
            } else {
                ProgressView("Loading plan catalog…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                EditorButtons(canSave: false, saveTitle: "Create Report", onCancel: { dismiss() }, onSave: {})
            }
        }
        .frame(width: 680, height: 700)
        .onAppear { title = Self.defaultTitle(for: market) }
    }

    /// Switches program, keeping a title the family typed, and remembers the choice.
    private func select(_ newMarket: Market) {
        guard newMarket != market else { return }
        if title == Self.defaultTitle(for: market) { title = Self.defaultTitle(for: newMarket) }
        chosenMarket = newMarket
        households.first?.market = newMarket
        selectedKeys = []
    }

    // MARK: - Baseline

    private func currentFEHBPlan(_ household: Household) -> CatalogPlan? {
        store.catalog?.plan(withKey: household.currentPlanKey)
    }

    private func currentMarketplacePlan(_ household: Household) -> CatalogPlan? {
        store.marketplaceCatalog?.plan(withKey: household.marketplaceCurrentPlanKey)
    }

    private func baselineChoices(_ household: Household) -> [Baseline] {
        [currentMarketplacePlan(household).map { _ in .currentMarketplacePlan },
         currentFEHBPlan(household).map { _ in .currentFEHBPlan }].compactMap(\.self) + [.none]
    }

    private func baselineChoice(_ household: Household) -> Baseline {
        if let chosenBaseline, baselineChoices(household).contains(chosenBaseline) { return chosenBaseline }
        return baselineChoices(household)[0]
    }

    private func baseline(catalog: PlanCatalog, household: Household) -> CatalogPlan? {
        guard market == .virginia else { return catalog.plan(withKey: household.currentPlanKey) }
        switch baselineChoice(household) {
        case .currentMarketplacePlan: return currentMarketplacePlan(household)
        case .currentFEHBPlan: return currentFEHBPlan(household)
        case .none: return nil
        }
    }

    private func includesTaxCredit(baseline: CatalogPlan?) -> Bool {
        chosenTaxCredit ?? (baseline?.market != .fehb)
    }

    // MARK: - Content

    private func content(catalog: PlanCatalog, household: Household) -> some View {
        let baseline = baseline(catalog: catalog, household: household)
        let taxCredit = includesTaxCredit(baseline: baseline)
        let candidates = candidates(catalog: catalog, household: household, baseline: baseline, includeTaxCredit: taxCredit)
        return VStack(spacing: 0) {
            Form {
                TextField("Title", text: $title)
                if market == .virginia {
                    Picker("Compared against", selection: Binding(
                        get: { baselineChoice(household) },
                        set: { chosenBaseline = $0; chosenTaxCredit = nil }
                    )) {
                        ForEach(baselineChoices(household), id: \.self) { choice in
                            switch choice {
                            case .currentMarketplacePlan:
                                Text("\(currentMarketplacePlan(household)?.displayName ?? "") (current marketplace plan)").tag(choice)
                            case .currentFEHBPlan:
                                Text("\(currentFEHBPlan(household)?.displayName ?? "") (current FEHB plan)").tag(choice)
                            case .none:
                                Text("Nothing: just the plans I pick").tag(choice)
                            }
                        }
                    }
                    Toggle(isOn: Binding(get: { taxCredit }, set: { chosenTaxCredit = $0 })) {
                        Text("Include the premium tax credit")
                        Text(baseline?.market == .fehb
                             ? "People offered affordable job-based coverage such as FEHB generally can't get it. Turn it on to see prices after leaving that job."
                             : "The marketplace's estimate from your income in Settings → Household.")
                    }
                } else {
                    LabeledContent("Compared against") {
                        Text(baseline.map { "\($0.displayName) (current plan)" } ?? "No current plan set")
                            .foregroundStyle(baseline == nil ? .orange : .primary)
                    }
                }
                LabeledContent("Coverage") {
                    Text(catalog.marketplace.map { "\($0.request.householdDescription) · ZIP \($0.request.zipCode)" }
                         ?? "\(household.enrollmentType.displayName) · ZIP \(household.zipCode)")
                }
            }
            .formStyle(.grouped)
            .frame(height: market == .virginia ? 250 : 170)

            HStack {
                Text("Choose up to \(Self.maxComparisons) plans (\(selectedKeys.count) selected)")
                    .font(.headline)
                Spacer()
                TextField("Search", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
            }
            .padding(.horizontal)
            .padding(.bottom, 6)

            List {
                ForEach(candidates, id: \.plan.key) { candidate in
                    candidateRow(candidate)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.caption).padding(.top, 6)
            }
            Text("Sorted by estimated yearly cost with expected use (premium + medical costs; drugs not included yet).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            EditorButtons(
                canSave: !selectedKeys.isEmpty || baseline != nil,
                saveTitle: "Create Report",
                onCancel: { dismiss() },
                onSave: { create(catalog: catalog, household: household, baseline: baseline, includeTaxCredit: taxCredit) }
            )
        }
    }

    private struct Candidate {
        let plan: CatalogPlan
        let estimate: PlanCostEstimate
    }

    private func candidates(catalog: PlanCatalog, household: Household, baseline: CatalogPlan?,
                            includeTaxCredit: Bool) -> [Candidate] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let usage = household.usage
        // Marketplace plans were quoted for the household's own location.
        let available = catalog.marketplace == nil ? catalog.plansAvailable(at: household.coverageLocation) : catalog.plans
        return available
            .filter { $0.key != baseline?.key }
            .filter { query.isEmpty || "\($0.displayName) \($0.planName)".lowercased().contains(query) }
            .map { Candidate(plan: $0, estimate: CostEngine.estimate(plan: $0, enrollmentType: household.enrollmentType, usage: usage,
                                                                     includeTaxCredit: includeTaxCredit)) }
            .sorted { ($0.estimate.total(.expected) ?? .greatestFiniteMagnitude) < ($1.estimate.total(.expected) ?? .greatestFiniteMagnitude) }
    }

    private func candidateRow(_ candidate: Candidate) -> some View {
        let key = candidate.plan.key
        let isSelected = selectedKeys.contains(key)
        return Toggle(isOn: Binding(
            get: { isSelected },
            set: { on in
                if on { if !selectedKeys.contains(key) { selectedKeys.append(key) } } else { selectedKeys.removeAll { $0 == key } }
            }
        )) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.plan.displayName)
                    Text(candidate.plan.kindDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(candidate.estimate.total(.expected).map(ReportComposer.money) ?? "—")
                        .monospacedDigit()
                    Text("premium \(candidate.estimate.annualPremium.map(ReportComposer.money) ?? "—")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .disabled(!isSelected && selectedKeys.count >= Self.maxComparisons)
    }

    private func create(catalog: PlanCatalog, household: Household, baseline: CatalogPlan?, includeTaxCredit: Bool) {
        let crossProgram = baseline.map { $0.market != market } ?? false
        let snapshot = ReportSnapshot.make(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Plan Comparison" : title,
            household: household,
            members: members,
            doctors: doctors,
            medications: medications,
            market: market,
            baseline: baseline,
            comparisons: selectedKeys.compactMap { catalog.plan(withKey: $0) },
            catalog: catalog,
            baselineCitation: crossProgram ? store.catalog?.source.citation : nil,
            includeTaxCredit: includeTaxCredit
        )
        do {
            let report = try ComparisonReport(snapshot: snapshot, markdown: ReportComposer.markdown(for: snapshot))
            context.insert(report)
            try context.save()
            onCreate(report)
            dismiss()
        } catch {
            errorMessage = "Could not save the report: \(error.localizedDescription)"
        }
    }
}
