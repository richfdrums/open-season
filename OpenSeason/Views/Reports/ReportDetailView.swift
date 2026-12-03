import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ReportDetailView: View {
    let report: ComparisonReport

    @Environment(\.modelContext) private var context
    @Environment(LookupRunner.self) private var runner
    @Query private var overrides: [FindingOverride]
    @Query(sort: \AIProviderProfile.createdAt) private var profiles: [AIProviderProfile]
    @Query private var servers: [MCPServer]
    @Query private var households: [Household]
    @Query private var members: [FamilyMember]
    @Query private var doctors: [Doctor]
    @Query private var medications: [Medication]

    @State private var webController = ReportWebController()
    @State private var exportError: String?
    @State private var showFindings = false
    @State private var confirmRedoAll = false
    @State private var updateMessage: String?

    /// The family's current settings, in report form.
    private var currentInputs: ReportInputs? {
        households.first.map {
            ReportInputs.current(household: $0, members: members, doctors: doctors, medications: medications)
        }
    }

    /// How settings differ from what this report was built with.
    private var settingsChanges: [String] {
        guard let snapshot = report.snapshot, let currentInputs else { return [] }
        return currentInputs.changes(since: snapshot.inputs)
    }

    private var pendingLookups: Int {
        report.snapshot.map { LookupPlanner.pendingCount(for: $0, existing: report.lookupRun) } ?? 0
    }

    /// The report is rebuilt from its snapshot, lookups and the current overrides.
    private var markdown: String {
        guard let snapshot = report.snapshot else { return report.markdown }
        return ReportComposer.markdown(for: snapshot, lookups: report.lookupRun, overrides: overrides.map(\.value))
    }

    var body: some View {
        let markdown = markdown
        let changes = settingsChanges
        VStack(spacing: 0) {
            if !changes.isEmpty && !runner.isRunning(report) {
                HStack {
                    Label("Your settings changed since this report was made: \(changes.joined(separator: ", ")).",
                          systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    Button("Update from Settings") { updateFromSettings() }
                        .help("Use your current family, doctors, medications and usage in this report. Plans and premiums stay the same.")
                }
                .padding(10)
                .background(.yellow.opacity(0.15))
                Divider()
            }
            MarkdownWebView(markdown: markdown, controller: webController)
            if runner.isRunning(report) {
                Divider()
                LookupProgressView()
            } else if let message = runner.lastError ?? runner.lastMessage ?? updateMessage {
                Divider()
                HStack {
                    Label(message, systemImage: runner.lastError == nil ? "info.circle" : "exclamationmark.triangle")
                        .foregroundStyle(runner.lastError == nil ? Color.secondary : Color.orange)
                    Spacer()
                }
                .padding(10)
            }
        }
        .inspector(isPresented: $showFindings) {
            if let snapshot = report.snapshot {
                FindingsInspector(snapshot: snapshot, lookups: report.lookupRun)
                    .inspectorColumnWidth(min: 300, ideal: 380, max: 520)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Button("Look Up Missing Items") { startLookups(.missingOnly) }
                        .disabled(pendingLookups == 0)
                    Divider()
                    Button("Redo All Lookups…") { confirmRedoAll = true }
                } label: {
                    Label(lookupButtonTitle, systemImage: "sparkles")
                } primaryAction: {
                    startLookups(.missingOnly)
                }
                .disabled(runner.isRunning)
                .help(pendingLookups == 0
                      ? "Everything has been looked up. Use the menu to redo all lookups."
                      : "Look up \(pendingLookups) item(s) that haven't been checked yet")
                Toggle(isOn: $showFindings) {
                    Label("Findings", systemImage: "checklist")
                }
                .help("Review findings and set your own answers")
                Button("Copy Markdown", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(markdown, forType: .string)
                }
                .help("Copy the report as Markdown")
                Button("Export Markdown…", systemImage: "square.and.arrow.up") { exportMarkdown(markdown) }
                    .help("Save the report as a Markdown file")
                Button("Print…", systemImage: "printer") { webController.printReport(title: report.title) }
                    .keyboardShortcut("p", modifiers: .command)
                    .help("Print, or save as PDF from the print dialog")
            }
        }
        .onChange(of: markdown) { _, updated in
            report.markdown = updated
        }
        .confirmationDialog("Redo all lookups?", isPresented: $confirmRedoAll) {
            Button("Redo All Lookups", role: .destructive) { startLookups(.all) }
        } message: {
            Text("Every medication and doctor is looked up again for every plan, replacing the AI's current findings. Answers you set yourself are kept.")
        }
        .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var lookupButtonTitle: String {
        if report.lookupRun == nil { return "Run AI Lookups" }
        let pending = pendingLookups
        return pending == 0 ? "Lookups Done" : "Look Up \(pending) New"
    }

    private func startLookups(_ mode: LookupPlanner.Mode) {
        updateMessage = nil
        runner.start(report: report, context: context, profiles: profiles, servers: servers, mode: mode)
    }

    private func updateFromSettings() {
        guard let snapshot = report.snapshot, let currentInputs else { return }
        let changes = currentInputs.changes(since: snapshot.inputs)
        do {
            report.snapshotData = try JSONEncoder().encode(snapshot.withInputs(currentInputs))
            try context.save()
            let pending = LookupPlanner.pendingCount(for: snapshot.withInputs(currentInputs), existing: report.lookupRun)
            updateMessage = "Updated (\(changes.joined(separator: ", ")))."
                + (pending > 0 ? " \(pending) new item(s) to look up: click Look Up \(pending) New." : "")
        } catch {
            updateMessage = "Couldn't update the report: \(error.localizedDescription)"
        }
    }

    private func exportMarkdown(_ markdown: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(report.title).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = error.localizedDescription
        }
    }
}

private struct LookupProgressView: View {
    @Environment(LookupRunner.self) private var runner

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ProgressView(value: Double(runner.completedPlans), total: Double(max(runner.totalPlans, 1)))
                    .frame(width: 160)
                Text(runner.currentPlan.map { "Plan \(runner.completedPlans + 1) of \(runner.totalPlans): \($0)" } ?? "Starting…")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Button("Cancel", role: .cancel) { runner.cancel() }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(runner.log.suffix(60).enumerated()), id: \.offset) { index, line in
                            Text(line).font(.caption.monospaced()).foregroundStyle(.secondary).id(index)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 90)
                .onChange(of: runner.log.count) { _, _ in
                    proxy.scrollTo(min(runner.log.count, 60) - 1, anchor: .bottom)
                }
            }
            Text("Each plan takes a minute or more. Results are saved as each plan finishes.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(.bar)
    }
}

/// Lists every finding per plan, with a menu to set the family's own answer.
private struct FindingsInspector: View {
    let snapshot: ReportSnapshot
    let lookups: LookupRun?

    @Environment(\.modelContext) private var context
    @Query private var overrides: [FindingOverride]

    var body: some View {
        List {
            if lookups == nil {
                Text("No AI lookups yet. You can still set answers you already know.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(snapshot.plans) { plan in
                let resolved = ResolvedFindings.resolve(plan: plan, snapshot: snapshot, run: lookups, overrides: overrides.map(\.value))
                Section(plan.displayName) {
                    ForEach(resolved.medications, id: \.medication) { finding in
                        FindingRow(
                            title: finding.medication,
                            status: finding.covered,
                            yesLabel: "Covered", noLabel: "Not covered",
                            detail: [finding.tier, finding.priorAuthorization == .yes ? "prior approval" : nil].compactMap(\.self).joined(separator: " · "),
                            confidence: finding.confidence,
                            userConfirmed: finding.userConfirmed == true,
                            sourceURL: finding.sourceURL ?? plan.formularyURL.webURL?.absoluteString,
                            onSet: { set(plan: plan, kind: .medication, name: finding.medication, status: $0) }
                        )
                    }
                    ForEach(resolved.doctors, id: \.doctor) { finding in
                        FindingRow(
                            title: finding.doctor,
                            status: finding.inNetwork,
                            yesLabel: "In network", noLabel: "Out of network",
                            detail: finding.details,
                            confidence: finding.confidence,
                            userConfirmed: finding.userConfirmed == true,
                            sourceURL: finding.sourceURL ?? finding.checkURL,
                            onSet: { set(plan: plan, kind: .doctor, name: finding.doctor, status: $0) }
                        )
                    }
                }
            }
        }
    }

    /// nil clears the family's answer.
    private func set(plan: CatalogPlan, kind: FindingKind, name: String, status: TriState?) {
        let existing = overrides.first { $0.value.matches(planKey: plan.key, kind: kind, itemName: name) }
        if let status {
            if let existing {
                existing.statusRaw = status.rawValue
                existing.updatedAt = .now
            } else {
                context.insert(FindingOverride(planKey: plan.key, kind: kind, itemName: name, status: status))
            }
        } else if let existing {
            context.delete(existing)
        }
        try? context.save()
    }
}

private struct FindingRow: View {
    let title: String
    let status: TriState
    let yesLabel: String
    let noLabel: String
    let detail: String
    let confidence: Confidence
    let userConfirmed: Bool
    let sourceURL: String?
    let onSet: (TriState?) -> Void

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: status == .yes ? "checkmark.circle.fill" : status == .no ? "xmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(status == .yes ? .green : status == .no ? .red : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(userConfirmed ? "You confirmed" : confidence.displayName)
                    .font(.caption)
                    .foregroundStyle(userConfirmed ? .blue : .secondary)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                if let url = sourceURL?.webURL {
                    Link("Open source", destination: url).font(.caption)
                }
            }
            Spacer()
            Menu {
                Button(yesLabel) { onSet(.yes) }
                Button(noLabel) { onSet(.no) }
                if userConfirmed {
                    Divider()
                    Button("Use AI finding") { onSet(nil) }
                }
            } label: {
                Image(systemName: "pencil.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Set your own answer for this plan")
        }
        .padding(.vertical, 2)
    }
}
