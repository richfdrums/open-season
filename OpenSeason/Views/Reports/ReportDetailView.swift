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
    @State private var showInspector = false
    @State private var inspectorPane = InspectorPane.findings
    @State private var chat = ChatSession()
    @State private var confirmRedoAll = false
    @State private var updateMessage: String?
    @State private var modelChoiceTask: AITask?
    @State private var writing: String?
    @State private var writeTask: Task<Void, Never>?
    @State private var summaryError: String?
    @AppStorage(LookupPlanner.includeDoctorsKey) private var includeDoctors = true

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
        report.snapshot.map { LookupPlanner.pendingCount(for: $0, existing: report.lookupRun, includeDoctors: includeDoctors) } ?? 0
    }

    /// The report is rebuilt from its snapshot, lookups and the current overrides.
    private var markdown: String {
        guard let snapshot = report.snapshot else { return report.markdown }
        return ReportComposer.markdown(for: snapshot, lookups: report.lookupRun, overrides: overrides.map(\.value),
                                       narrative: report.narrative)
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
            } else if let writing {
                Divider()
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Writing summary with \(writing)…")
                    Spacer()
                    Button("Cancel", role: .cancel) { writeTask?.cancel() }
                }
                .padding(10)
                .background(.bar)
            } else if let message = summaryError ?? runner.lastError ?? runner.lastMessage ?? updateMessage {
                Divider()
                HStack {
                    let isError = summaryError != nil || runner.lastError != nil
                    Label(message, systemImage: isError ? "exclamationmark.triangle" : "info.circle")
                        .foregroundStyle(isError ? Color.orange : Color.secondary)
                    Spacer()
                }
                .padding(10)
            }
        }
        .inspector(isPresented: $showInspector) {
            VStack(spacing: 0) {
                Picker("Panel", selection: $inspectorPane) {
                    Text("Findings").tag(InspectorPane.findings)
                    Text("Ask AI").tag(InspectorPane.chat)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)
                Divider()
                switch inspectorPane {
                case .findings:
                    if let snapshot = report.snapshot {
                        FindingsInspector(snapshot: snapshot, lookups: report.lookupRun)
                    }
                case .chat:
                    ChatPanel(report: report, session: chat)
                }
            }
            .inspectorColumnWidth(min: 300, ideal: 400, max: 560)
        }
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    // Not disabled when nothing is pending: toolbar menu items don't refresh their
                    // enabled state reliably. The runner says when there's nothing to do.
                    Button("Look Up Missing Items") { startLookups(.missingOnly) }
                    Button("Look Up With a Different Model…") { modelChoiceTask = .lookups }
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
                Menu {
                    Button(report.narrative == nil ? "Write Summary" : "Rewrite Summary") { writeSummary() }
                    Button("Write With a Different Model…") { modelChoiceTask = .reportWriting }
                    if report.narrative != nil {
                        Divider()
                        Button("Remove Summary", role: .destructive) {
                            report.narrative = nil
                            try? context.save()
                        }
                    }
                } label: {
                    Label(report.narrative == nil ? "Write Summary" : "Rewrite Summary", systemImage: "text.badge.star")
                } primaryAction: {
                    writeSummary()
                }
                .disabled(writing != nil || runner.isRunning(report))
                .help("Have AI write a plain-English summary from this report's facts")
                Toggle(isOn: paneBinding(.findings)) {
                    Label("Findings", systemImage: "checklist")
                }
                .help("Review findings and set your own answers")
                Toggle(isOn: paneBinding(.chat)) {
                    Label("Ask AI", systemImage: "bubble.left.and.text.bubble.right")
                }
                .help("Ask AI questions about this report")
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
        .sheet(item: $modelChoiceTask) { task in
            ModelChoiceSheet(task: task, profiles: profiles) { config in
                if task == .lookups {
                    startLookups(.missingOnly, config: config)
                } else {
                    writeSummary(config: config)
                }
            }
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

    enum InspectorPane: Hashable {
        case findings
        case chat
    }

    /// On when the side panel shows this pane; turning it on switches to it.
    private func paneBinding(_ pane: InspectorPane) -> Binding<Bool> {
        Binding(
            get: { showInspector && inspectorPane == pane },
            set: { on in
                if on { inspectorPane = pane }
                showInspector = on
            }
        )
    }

    private var lookupButtonTitle: String {
        if report.lookupRun == nil { return "Run AI Lookups" }
        let pending = pendingLookups
        return pending == 0 ? "Lookups Done" : "Look Up \(pending) New"
    }

    private func startLookups(_ mode: LookupPlanner.Mode, config: ProviderConfig? = nil) {
        updateMessage = nil
        summaryError = nil
        runner.start(report: report, context: context, profiles: profiles, servers: servers, mode: mode, configOverride: config)
    }

    /// Writes the "Our take" summary with the report-writing provider (or a one-off choice).
    private func writeSummary(config override: ProviderConfig? = nil) {
        summaryError = nil
        updateMessage = nil
        guard let snapshot = report.snapshot else { return }
        guard let config = override ?? AITask.reportWriting.profile(from: profiles)?.config() else {
            summaryError = "Add an AI provider in Settings → AI first."
            return
        }
        let client: any LLMClient
        do {
            client = try LLMClientFactory.make(config)
        } catch {
            summaryError = error.localizedDescription
            return
        }
        let input = ReportComposer.writerInput(for: snapshot, lookups: report.lookupRun, overrides: overrides.map(\.value))
        writing = config.summary
        writeTask = Task {
            defer { writing = nil }
            do {
                let narrative = try await ReportWriter(client: client, providerSummary: config.summary,
                                                       market: snapshot.resolvedMarket)
                    .write(report: input.markdown, aliases: input.aliases)
                guard !Task.isCancelled else { return }
                report.narrative = narrative
                try? context.save()
            } catch {
                if !Task.isCancelled { summaryError = "Couldn't write the summary: \(error.localizedDescription)" }
            }
        }
    }

    private func updateFromSettings() {
        guard let snapshot = report.snapshot, let currentInputs else { return }
        let changes = currentInputs.changes(since: snapshot.inputs)
        do {
            report.snapshotData = try JSONEncoder().encode(snapshot.withInputs(currentInputs))
            try context.save()
            let pending = LookupPlanner.pendingCount(for: snapshot.withInputs(currentInputs), existing: report.lookupRun,
                                                     includeDoctors: includeDoctors)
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
                let sameNetwork = snapshot.plans.filter { $0.key != plan.key && $0.networkGroup == plan.networkGroup }
                Section {
                    // Row IDs include the plan: the same names appear in every plan's section, and
                    // repeated IDs make the list show one plan's row in another's place.
                    ForEach(resolved.medications.map { FindingRowItem(planKey: plan.key, name: $0.medication, value: $0) }) { row in
                        let finding = row.value
                        FindingRow(
                            title: finding.medication,
                            status: finding.covered,
                            yesLabel: "Covered", noLabel: "Not covered",
                            detail: [finding.tier, finding.priorAuthorization == .yes ? "prior approval" : nil].compactMap(\.self).joined(separator: " · "),
                            confidence: finding.confidence,
                            userConfirmed: finding.userConfirmed == true,
                            sharedFrom: nil,
                            sourceURL: finding.sourceURL ?? plan.formularyURL.webURL?.absoluteString,
                            onSet: { set(plan: plan, kind: .medication, name: finding.medication, status: $0) }
                        )
                    }
                    ForEach(resolved.doctors.map { FindingRowItem(planKey: plan.key, name: $0.doctor, value: $0) }) { row in
                        let finding = row.value
                        FindingRow(
                            title: finding.doctor,
                            status: finding.inNetwork,
                            yesLabel: "In network", noLabel: "Out of network",
                            detail: finding.details,
                            confidence: finding.confidence,
                            userConfirmed: finding.userConfirmed == true,
                            sharedFrom: finding.sharedFrom,
                            fromMarketplace: finding.fromMarketplace == true,
                            sourceURL: finding.sourceURL ?? finding.checkURL,
                            onSet: { set(plan: plan, kind: .doctor, name: finding.doctor, status: $0) }
                        )
                    }
                } header: {
                    Text(plan.displayName)
                } footer: {
                    if !snapshot.doctors.isEmpty && !sameNetwork.isEmpty {
                        Text("Same network as \(sameNetwork.map(\.optionName).joined(separator: ", ")): your doctor answers here apply there too.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// nil clears the family's answer (for a shared doctor answer, on every option of that network).
    private func set(plan: CatalogPlan, kind: FindingKind, name: String, status: TriState?) {
        let existing = overrides.first { $0.value.matches(planKey: plan.key, kind: kind, itemName: name) }
        if let status {
            if let existing {
                existing.statusRaw = status.rawValue
                existing.updatedAt = .now
                existing.networkGroup = plan.networkGroup
            } else {
                context.insert(FindingOverride(planKey: plan.key, kind: kind, itemName: name, status: status,
                                               networkGroup: plan.networkGroup))
            }
        } else if let existing {
            context.delete(existing)
        } else if let shared = overrides.first(where: { $0.value.sharesNetwork(with: plan, snapshot: snapshot, itemName: name) }) {
            context.delete(shared)
        }
        try? context.save()
    }
}

/// One finding row, identified by plan and item.
private struct FindingRowItem<Value>: Identifiable {
    let planKey: String
    let name: String
    let value: Value

    var id: String { "\(planKey)|\(name.lowercased())" }
}

private struct FindingRow: View {
    let title: String
    let status: TriState
    let yesLabel: String
    let noLabel: String
    let detail: String
    let confidence: Confidence
    let userConfirmed: Bool
    let sharedFrom: String?
    var fromMarketplace = false
    let sourceURL: String?
    let onSet: (TriState?) -> Void

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: status == .yes ? "checkmark.circle.fill" : status == .no ? "xmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(status == .yes ? .green : status == .no ? .red : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(userConfirmed ? (sharedFrom.map { "You confirmed for \($0) (same network)" } ?? "You confirmed")
                     : fromMarketplace ? "Marketplace directory" : confidence.displayName)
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
                    Button(sharedFrom.map { "Use AI Finding (Also Clears \($0))" } ?? "Use AI Finding") { onSet(nil) }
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

/// Pick a provider and model for one run, without changing settings.
private struct ModelChoiceSheet: View {
    let task: AITask
    let profiles: [AIProviderProfile]
    let onRun: (ProviderConfig) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var profileID: UUID?
    @State private var model = ""
    @State private var models: [LLMModelInfo] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var showPicker = false

    private var profile: AIProviderProfile? { profiles.first { $0.profileID == profileID } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Provider", selection: $profileID) {
                        ForEach(profiles) { Text($0.name).tag(Optional($0.profileID)) }
                    }
                    HStack {
                        TextField("Model", text: $model)
                        Button(loading ? "Loading…" : "Choose…") { Task { await choose() } }
                            .disabled(loading || profile == nil)
                            .popover(isPresented: $showPicker, arrowEdge: .trailing) {
                                ModelPicker(models: models, selection: $model) { showPicker = false }
                            }
                    }
                    if let loadError { Text(loadError).font(.caption).foregroundStyle(.red) }
                } header: {
                    Text(task == .lookups ? "Model for these lookups" : "Model for this summary")
                } footer: {
                    Text("Only for this run. Your settings don't change.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            EditorButtons(
                canSave: profile != nil && !model.trimmingCharacters(in: .whitespaces).isEmpty,
                saveTitle: task == .lookups ? "Run Lookups" : "Write Summary",
                onCancel: { dismiss() },
                onSave: run
            )
        }
        .frame(width: 480, height: 260)
        .onAppear {
            let initial = task.profile(from: profiles)
            profileID = initial?.profileID
            model = initial?.model ?? ""
        }
        .onChange(of: profileID) { old, _ in
            guard old != nil else { return }
            model = profile?.model ?? ""
            models = []
        }
    }

    private func choose() async {
        guard let profile else { return }
        if models.isEmpty {
            loading = true
            defer { loading = false }
            do {
                var config = profile.config()
                config.requiresAPIKey = false
                models = try await LLMClientFactory.make(config).listModels()
            } catch {
                loadError = error.localizedDescription
                return
            }
        }
        showPicker = !models.isEmpty
    }

    private func run() {
        guard let profile else { return }
        var config = profile.config()
        config.model = model.trimmingCharacters(in: .whitespaces)
        dismiss()
        onRun(config)
    }
}
