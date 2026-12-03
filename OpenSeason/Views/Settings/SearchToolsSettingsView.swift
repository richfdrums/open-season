import SwiftData
import SwiftUI

/// MCP servers that give the AI extra tools during lookups (e.g. web search).
struct SearchToolsSettingsView: View {
    @Query(sort: \MCPServer.createdAt) private var servers: [MCPServer]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Optional. Lookups start from each plan's official drug list and provider directory links, so search is only a fallback. Servers run on this Mac as local processes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding()
            ManagedList(
                items: servers,
                addTitle: "Add MCP Server…",
                emptyTitle: "No Search Tools",
                emptySystemImage: "magnifyingglass",
                itemName: \.name
            ) { server in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name).fontWeight(.medium)
                        Text(server.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !server.isEnabled {
                        Text("Off").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } editor: { server in
                MCPServerEditor(server: server)
            }
        }
    }
}

private struct MCPServerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let server: MCPServer?

    @State private var presetID = "duckduckgo"
    @State private var name: String
    @State private var command: String
    @State private var isEnabled: Bool
    @State private var testing = false
    @State private var testResult: String?
    @State private var testFailed = false

    init(server: MCPServer?) {
        self.server = server
        let preset = MCPServerConfig.presets[0]
        _name = State(initialValue: server?.name ?? preset.name)
        _command = State(initialValue: server?.command ?? preset.command)
        _isEnabled = State(initialValue: server?.isEnabled ?? true)
    }

    private var note: String? {
        server == nil ? MCPServerConfig.presets.first { $0.id == presetID }?.note : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if server == nil {
                    Picker("Start from", selection: $presetID) {
                        ForEach(MCPServerConfig.presets) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: presetID) { _, id in
                        guard let preset = MCPServerConfig.presets.first(where: { $0.id == id }) else { return }
                        name = preset.name
                        command = preset.command
                        testResult = nil
                    }
                }
                TextField("Name", text: $name)
                TextField("Command", text: $command, prompt: Text("e.g. uvx duckduckgo-mcp-server"))
                    .font(.body.monospaced())
                Toggle("Use during lookups", isOn: $isEnabled)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    HStack {
                        Button(testing ? "Starting…" : "Test") { Task { await test() } }
                            .disabled(testing || command.trimmingCharacters(in: .whitespaces).isEmpty)
                        if testing { ProgressView().controlSize(.small) }
                    }
                    if let testResult {
                        Text(testResult)
                            .font(.caption)
                            .foregroundStyle(testFailed ? .red : .secondary)
                            .textSelection(.enabled)
                    }
                } footer: {
                    Text("The first test may take a minute while the server's package downloads.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            EditorButtons(
                canSave: !name.trimmingCharacters(in: .whitespaces).isEmpty && !command.trimmingCharacters(in: .whitespaces).isEmpty,
                onCancel: { dismiss() },
                onSave: save
            )
        }
        .frame(width: 520, height: 440)
    }

    private func test() async {
        testing = true
        testResult = nil
        defer { testing = false }
        let loaded = await MCPToolLoader.load([MCPServerConfig(name: name, command: command)])
        if let problem = loaded.problems.first {
            testFailed = true
            testResult = problem
        } else {
            testFailed = false
            testResult = "Connected. Tools: " + loaded.tools.map(\.tool.name).joined(separator: ", ")
        }
        await MCPToolLoader.stop(loaded)
    }

    private func save() {
        let target: MCPServer
        if let server {
            target = server
        } else {
            target = MCPServer(name: name, command: command)
            context.insert(target)
        }
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.command = command.trimmingCharacters(in: .whitespaces)
        target.isEnabled = isEnabled
        try? context.save()
        dismiss()
    }
}
