import SwiftData
import SwiftUI

struct AISettingsView: View {
    @Query(sort: \AIProviderProfile.createdAt) private var profiles: [AIProviderProfile]
    @AppStorage(LookupPlanner.includeDoctorsKey) private var includeDoctors = true

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(AITask.allCases) { task in
                        TaskProviderPicker(task: task, profiles: profiles)
                    }
                } header: {
                    Text("Use for")
                } footer: {
                    Text("The AI sees medication names, doctor names and types, your ZIP code, and family roles and ages. It never sees family names.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Toggle("Look up doctors with AI", isOn: $includeDoctors)
                } footer: {
                    Text("Most plans' provider directories are search apps the AI can't use, so doctors usually come back \"unknown\" with a link to check. Turn this off to save time and cost. Reports still link each plan's directory, and you can set answers in Findings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: 330)

            ManagedList(
                items: profiles,
                addTitle: "Add Provider…",
                emptyTitle: "No AI Providers",
                emptySystemImage: "sparkles",
                itemName: \.name
            ) { profile in
                ProviderRow(profile: profile)
            } editor: { profile in
                ProviderEditor(profile: profile)
            } onDelete: { profile in
                Keychain.delete(account: profile.keychainAccount)
            }
        }
    }
}

private struct TaskProviderPicker: View {
    let task: AITask
    let profiles: [AIProviderProfile]
    @AppStorage private var selectedID: String

    init(task: AITask, profiles: [AIProviderProfile]) {
        self.task = task
        self.profiles = profiles
        _selectedID = AppStorage(wrappedValue: "", task.defaultsKey)
    }

    var body: some View {
        let effective = task.profile(from: profiles)?.profileID.uuidString ?? ""
        Picker(task.displayName, selection: Binding(get: { effective }, set: { selectedID = $0 })) {
            if profiles.isEmpty { Text("None").tag("") }
            ForEach(profiles) { profile in
                Text("\(profile.name) · \(profile.model)").tag(profile.profileID.uuidString)
            }
        }
    }
}

private struct ProviderRow: View {
    let profile: AIProviderProfile

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).fontWeight(.medium)
                Text("\(profile.model.isEmpty ? "No model chosen" : profile.model) · \(profile.kind.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if profile.requiresAPIKey {
                if profile.hasAPIKey {
                    Label("Key saved", systemImage: "key.fill").labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.green)
                } else {
                    Label("No key", systemImage: "key").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

private struct ProviderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let profile: AIProviderProfile?

    @State private var presetID: String
    @State private var name: String
    @State private var kind: ProviderKind
    @State private var baseURL: String
    @State private var modelsURL: String
    @State private var model: String
    @State private var maxTokensField: String
    @State private var requiresAPIKey: Bool
    @State private var notes: String
    @State private var apiKey = ""
    @State private var hasSavedKey: Bool
    @State private var removeSavedKey = false

    @State private var models: [LLMModelInfo] = []
    @State private var modelError: String?
    @State private var loadingModels = false
    @State private var checks: [ConnectionCheck] = []
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    @State private var showModelPicker = false
    @State private var saveError: String?

    init(profile: AIProviderProfile?) {
        self.profile = profile
        let preset = ProviderPreset.openRouter
        _presetID = State(initialValue: profile == nil ? preset.id : "")
        _name = State(initialValue: profile?.name ?? preset.name)
        _kind = State(initialValue: profile?.kind ?? preset.kind)
        _baseURL = State(initialValue: profile?.baseURL ?? preset.baseURL)
        _modelsURL = State(initialValue: profile?.modelsURL ?? preset.modelsURL)
        _model = State(initialValue: profile?.model ?? preset.model)
        _maxTokensField = State(initialValue: profile?.maxTokensField ?? preset.maxTokensField)
        _requiresAPIKey = State(initialValue: profile?.requiresAPIKey ?? preset.requiresAPIKey)
        _notes = State(initialValue: profile?.notes ?? preset.notes)
        _hasSavedKey = State(initialValue: profile?.hasAPIKey ?? false)
    }

    private var draftConfig: ProviderConfig {
        let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = (profile != nil && !removeSavedKey) ? profile?.config().apiKey : nil
        return ProviderConfig(
            name: name, kind: kind, baseURL: baseURL, modelsURL: modelsURL, model: model,
            maxTokensField: maxTokensField, requiresAPIKey: requiresAPIKey,
            apiKey: typed.isEmpty ? saved : typed
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if profile == nil {
                    Picker("Start from", selection: $presetID) {
                        ForEach(ProviderPreset.all) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: presetID) { _, id in
                        if let preset = ProviderPreset.all.first(where: { $0.id == id }) { apply(preset) }
                    }
                }
                Section {
                    TextField("Name", text: $name)
                    Picker("API type", selection: $kind) {
                        ForEach(ProviderKind.allCases) { Text($0.displayName).tag($0) }
                    }
                    TextField("Base URL", text: $baseURL)
                    HStack {
                        TextField("Model", text: $model)
                        Button(loadingModels ? "Loading…" : "Choose…") {
                            Task {
                                if models.isEmpty { await loadModels() }
                                showModelPicker = !models.isEmpty
                            }
                        }
                        .disabled(loadingModels)
                        .popover(isPresented: $showModelPicker, arrowEdge: .trailing) {
                            ModelPicker(models: models, selection: $model) { showModelPicker = false }
                        }
                    }
                    if let selected = models.first(where: { $0.id == model }) {
                        Text([selected.priceLabel, selected.supportsTools == false ? "can't call tools, so it can't do lookups" : nil]
                            .compactMap(\.self).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(selected.supportsTools == false ? .orange : .secondary)
                    }
                    if let modelError {
                        Text(modelError).font(.caption).foregroundStyle(.red)
                    }
                }
                Section("API key") {
                    Toggle("Requires an API key", isOn: $requiresAPIKey)
                    if requiresAPIKey {
                        if hasSavedKey && !removeSavedKey {
                            HStack {
                                Label("Saved in your Keychain", systemImage: "key.fill").foregroundStyle(.green)
                                Spacer()
                                Button("Remove", role: .destructive) { removeSavedKey = true }
                            }
                        }
                        SecureField(hasSavedKey && !removeSavedKey ? "Paste a new key to replace it" : "Paste API key", text: $apiKey)
                    }
                }
                if kind == .openAICompatible {
                    Section("Advanced") {
                        TextField("Models list URL (optional)", text: $modelsURL)
                        Picker("Token limit parameter", selection: $maxTokensField) {
                            Text("max_tokens").tag("max_tokens")
                            Text("max_completion_tokens").tag("max_completion_tokens")
                        }
                    }
                }
                if !notes.isEmpty {
                    Text(notes).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    HStack {
                        Button(testing ? "Testing…" : "Test Connection") {
                            testTask = Task { await test() }
                        }
                        .disabled(testing || model.isEmpty)
                        if testing {
                            ProgressView().controlSize(.small)
                            Button("Cancel") { testTask?.cancel() }
                        }
                    }
                    ForEach(checks) { check in
                        Label {
                            VStack(alignment: .leading) {
                                Text(check.title).fontWeight(.medium)
                                Text(check.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        } icon: {
                            Image(systemName: check.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(check.passed ? .green : .red)
                        }
                    }
                }
                if let saveError {
                    Text(saveError).foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            EditorButtons(
                canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty && !baseURL.isEmpty,
                onCancel: { dismiss() },
                onSave: save
            )
        }
        .frame(width: 560, height: 680)
    }

    private func apply(_ preset: ProviderPreset) {
        name = preset.name
        kind = preset.kind
        baseURL = preset.baseURL
        modelsURL = preset.modelsURL
        model = preset.model
        maxTokensField = preset.maxTokensField
        requiresAPIKey = preset.requiresAPIKey
        notes = preset.notes
        models = []
        checks = []
    }

    private func loadModels() async {
        loadingModels = true
        modelError = nil
        defer { loadingModels = false }
        do {
            var config = draftConfig
            config.requiresAPIKey = false // many providers list models without a key
            models = try await LLMClientFactory.make(config).listModels()
                .sorted { $0.id < $1.id }
            if models.isEmpty { modelError = "The provider listed no models." }
        } catch {
            modelError = error.localizedDescription
        }
    }

    private func test() async {
        testing = true
        checks = []
        defer { testing = false }
        let client: any LLMClient
        do {
            client = try LLMClientFactory.make(draftConfig)
        } catch {
            checks = [ConnectionCheck(title: "Setup", passed: false, detail: error.localizedDescription)]
            return
        }
        // Stop after 3 minutes (local models can be slow to load), or when cancelled.
        let results = await withTaskGroup(of: [ConnectionCheck]?.self) { group in
            group.addTask { await ConnectionTester.run(client) }
            group.addTask {
                try? await Task.sleep(for: .seconds(180))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if Task.isCancelled {
            checks = [ConnectionCheck(title: "Test", passed: false, detail: "Cancelled.")]
        } else {
            checks = results ?? [ConnectionCheck(title: "Test", passed: false, detail: "No answer within 3 minutes.")]
        }
    }

    private func save() {
        let target: AIProviderProfile
        if let profile {
            target = profile
        } else {
            target = AIProviderProfile(preset: ProviderPreset.all.first { $0.id == presetID } ?? .custom)
            context.insert(target)
        }
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.kind = kind
        target.baseURL = baseURL.trimmingCharacters(in: .whitespaces)
        target.modelsURL = modelsURL.trimmingCharacters(in: .whitespaces)
        target.model = model.trimmingCharacters(in: .whitespaces)
        target.maxTokensField = maxTokensField
        target.requiresAPIKey = requiresAPIKey
        target.notes = notes
        do {
            let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                try Keychain.set(typed, account: target.keychainAccount)
                target.keyUpdatedAt = .now
            } else if removeSavedKey {
                Keychain.delete(account: target.keychainAccount)
                target.keyUpdatedAt = .now
            }
            try context.save()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Searchable list of a provider's models, with prices and tool support.
struct ModelPicker: View {
    let models: [LLMModelInfo]
    @Binding var selection: String
    let onDone: () -> Void

    @State private var search = ""
    @State private var toolsOnly = true

    private var filtered: [LLMModelInfo] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return models
            .filter { !toolsOnly || $0.supportsTools != false }
            .filter { query.isEmpty || "\($0.id) \($0.name ?? "")".lowercased().contains(query) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Search models", text: $search)
                    .textFieldStyle(.roundedBorder)
                Toggle("Tool calling only", isOn: $toolsOnly)
                    .toggleStyle(.checkbox)
                    .help("Lookups need a model that can call tools")
            }
            List(filtered) { info in
                Button {
                    selection = info.id
                    onDone()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(info.id).font(.body.monospaced())
                            if let name = info.name, name != info.id {
                                Text(name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            if let price = info.priceLabel { Text(price).font(.caption).monospacedDigit() }
                            if let context = info.contextLength {
                                Text("\((context / 1000).formatted())K context").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if info.id == selection { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("\(filtered.count) of \(models.count) models").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 520, height: 460)
    }
}
