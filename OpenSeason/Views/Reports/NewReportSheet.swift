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

    @State private var title = "\(OPMSource.planYear) Plan Comparison — \(Date.now.formatted(date: .abbreviated, time: .omitted))"
    @State private var selectedKeys: [String] = []
    @State private var searchText = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if let household = households.first, let catalog = store.catalog(for: household.market) {
                content(catalog: catalog, household: household)
            } else if households.first?.market == .virginia {
                ContentUnavailableView("No Plans Yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Get your plans from the marketplace in the Plan Catalog first."))
                EditorButtons(canSave: false, saveTitle: "Create Report", onCancel: { dismiss() }, onSave: {})
            } else {
                ProgressView("Loading plan catalog…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                EditorButtons(canSave: false, saveTitle: "Create Report", onCancel: { dismiss() }, onSave: {})
            }
        }
        .frame(width: 680, height: 640)
    }

    private func content(catalog: PlanCatalog, household: Household) -> some View {
        let baseline = catalog.plan(withKey: household.currentPlanKey)
        let candidates = candidates(catalog: catalog, household: household, baseline: baseline)
        return VStack(spacing: 0) {
            Form {
                TextField("Title", text: $title)
                LabeledContent("Compared against") {
                    Text(baseline.map { "\($0.displayName) (current plan)" } ?? "No current plan set")
                        .foregroundStyle(baseline == nil ? .orange : .primary)
                }
                LabeledContent("Coverage") {
                    Text(catalog.marketplace.map { "\($0.request.householdDescription) · ZIP \($0.request.zipCode)" }
                         ?? "\(household.enrollmentType.displayName) · ZIP \(household.zipCode)")
                }
            }
            .formStyle(.grouped)
            .frame(height: 170)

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
                onSave: { create(catalog: catalog, household: household, baseline: baseline) }
            )
        }
    }

    private struct Candidate {
        let plan: CatalogPlan
        let estimate: PlanCostEstimate
    }

    private func candidates(catalog: PlanCatalog, household: Household, baseline: CatalogPlan?) -> [Candidate] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let usage = household.usage
        // Marketplace plans were quoted for the household's own location.
        let available = catalog.marketplace == nil ? catalog.plansAvailable(at: household.coverageLocation) : catalog.plans
        return available
            .filter { $0.key != baseline?.key }
            .filter { query.isEmpty || "\($0.displayName) \($0.planName)".lowercased().contains(query) }
            .map { Candidate(plan: $0, estimate: CostEngine.estimate(plan: $0, enrollmentType: household.enrollmentType, usage: usage)) }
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
                    Text("\(candidate.plan.networkType) · \(candidate.plan.optionType)")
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

    private func create(catalog: PlanCatalog, household: Household, baseline: CatalogPlan?) {
        let snapshot = ReportSnapshot.make(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Plan Comparison" : title,
            household: household,
            members: members,
            doctors: doctors,
            medications: medications,
            baseline: baseline,
            comparisons: selectedKeys.compactMap { catalog.plan(withKey: $0) },
            catalog: catalog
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
