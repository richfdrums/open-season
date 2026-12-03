import SwiftData
import SwiftUI

struct ReportsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ComparisonReport.createdAt, order: .reverse) private var reports: [ComparisonReport]

    @State private var selection: PersistentIdentifier?
    @State private var showingNewReport = false
    @State private var pendingDelete: ComparisonReport?

    private var selectedReport: ComparisonReport? {
        reports.first { $0.persistentModelID == selection }
    }

    var body: some View {
        HSplitView {
            reportList
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 380)
            Group {
                if let selectedReport {
                    ReportDetailView(report: selectedReport)
                        .id(selectedReport.persistentModelID)
                } else if reports.isEmpty {
                    ContentUnavailableView {
                        Label("No Reports Yet", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("Compare your current plan with up to four others.")
                    } actions: {
                        Button("New Comparison…") { showingNewReport = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView("Select a Report", systemImage: "doc.text")
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Reports")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Comparison…", systemImage: "plus") { showingNewReport = true }
                    .help("Create a new comparison report")
            }
        }
        .sheet(isPresented: $showingNewReport) {
            NewReportSheet { report in selection = report.persistentModelID }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.title ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { report in
            Button("Delete", role: .destructive) {
                if selection == report.persistentModelID { selection = nil }
                context.delete(report)
                try? context.save()
            }
        } message: { _ in
            Text("This can't be undone.")
        }
        .onAppear {
            if selection == nil { selection = reports.first?.persistentModelID }
        }
    }

    private var reportList: some View {
        List(selection: $selection) {
            ForEach(reports) { report in
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.title).fontWeight(.medium).lineLimit(2)
                    Text("\(report.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(report.planKeys.count) plans")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
        .contextMenu(forSelectionType: PersistentIdentifier.self) { ids in
            if let id = ids.first, let report = reports.first(where: { $0.persistentModelID == id }) {
                Button("Delete…", role: .destructive) { pendingDelete = report }
            }
        }
        .onDeleteCommand {
            pendingDelete = selectedReport
        }
    }
}
