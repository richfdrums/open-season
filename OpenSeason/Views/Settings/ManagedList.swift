import SwiftData
import SwiftUI

/// What an editor sheet is editing: a new item, or an existing one.
enum EditorTarget<Model: PersistentModel>: Identifiable {
    case new
    case existing(Model)

    var id: PersistentIdentifier? { model?.persistentModelID }

    var model: Model? {
        if case .existing(let model) = self { model } else { nil }
    }
}

/// A Mac-style list with add / edit / remove controls and an editor sheet.
struct ManagedList<Model: PersistentModel, Row: View, Editor: View>: View {
    let items: [Model]
    let addTitle: String
    let emptyTitle: String
    let emptySystemImage: String
    let itemName: (Model) -> String
    @ViewBuilder let row: (Model) -> Row
    @ViewBuilder let editor: (Model?) -> Editor
    /// Called just before an item is deleted (e.g. to remove related secrets).
    var onDelete: (Model) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @State private var selection: PersistentIdentifier?
    @State private var editing: EditorTarget<Model>?
    @State private var pendingDelete: Model?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if items.isEmpty {
                    ContentUnavailableView {
                        Label(emptyTitle, systemImage: emptySystemImage)
                    } actions: {
                        Button(addTitle) { editing = .new }
                    }
                } else {
                    List(selection: $selection) {
                        ForEach(items) { item in
                            row(item)
                        }
                    }
                    .contextMenu(forSelectionType: PersistentIdentifier.self) { ids in
                        if let item = item(for: ids.first) {
                            Button("Edit…") { editing = .existing(item) }
                            Button("Remove…", role: .destructive) { pendingDelete = item }
                        }
                    } primaryAction: { ids in
                        if let item = item(for: ids.first) { editing = .existing(item) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack {
                Button(addTitle, systemImage: "plus") { editing = .new }
                Button("Edit…", systemImage: "pencil") {
                    if let item = item(for: selection) { editing = .existing(item) }
                }
                .disabled(selection == nil)
                Button("Remove…", systemImage: "minus") {
                    pendingDelete = item(for: selection)
                }
                .disabled(selection == nil)
                Spacer()
            }
            .padding(8)
        }
        .sheet(item: $editing) { target in
            editor(target.model)
        }
        .confirmationDialog(
            "Remove \(pendingDelete.map(itemName) ?? "item")?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { item in
            Button("Remove", role: .destructive) {
                if selection == item.persistentModelID { selection = nil }
                onDelete(item)
                context.delete(item)
                try? context.save()
            }
        }
    }

    private func item(for id: PersistentIdentifier?) -> Model? {
        guard let id else { return nil }
        return items.first { $0.persistentModelID == id }
    }
}

/// Standard Cancel / Save footer for editor sheets.
struct EditorButtons: View {
    let canSave: Bool
    var saveTitle = "Save"
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button(saveTitle, action: onSave)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .padding()
    }
}

/// Toggles for choosing which family members something applies to.
struct PatientPicker: View {
    let members: [FamilyMember]
    @Binding var selected: Set<PersistentIdentifier>

    var body: some View {
        ForEach(members) { member in
            Toggle(
                member.name,
                isOn: Binding(
                    get: { selected.contains(member.persistentModelID) },
                    set: { isOn in
                        if isOn {
                            selected.insert(member.persistentModelID)
                        } else {
                            selected.remove(member.persistentModelID)
                        }
                    }
                )
            )
        }
    }
}
