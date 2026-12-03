import SwiftData
import SwiftUI

struct MedicationsSettingsView: View {
    @Query(sort: \Medication.name) private var medications: [Medication]

    var body: some View {
        ManagedList(
            items: medications,
            addTitle: "Add a Medication…",
            emptyTitle: "No Medications",
            emptySystemImage: "pills",
            itemName: \.name
        ) { medication in
            VStack(alignment: .leading, spacing: 2) {
                Text(medication.name).fontWeight(.medium)
                Text([medication.dosage, PeopleList.names(medication.patients)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } editor: { medication in
            MedicationEditor(medication: medication)
        }
    }
}

private struct MedicationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \FamilyMember.sortOrder) private var members: [FamilyMember]

    let medication: Medication?

    @State private var name: String
    @State private var dosage: String
    @State private var notes: String
    @State private var patientIDs: Set<PersistentIdentifier>

    init(medication: Medication?) {
        self.medication = medication
        _name = State(initialValue: medication?.name ?? "")
        _dosage = State(initialValue: medication?.dosage ?? "")
        _notes = State(initialValue: medication?.notes ?? "")
        _patientIDs = State(initialValue: Set(medication?.patients.map(\.persistentModelID) ?? []))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Skyrizi"))
                    TextField("Dosage", text: $dosage, prompt: Text("Optional, e.g. 150 mg every 12 weeks"))
                }
                Section("Taken by") {
                    PatientPicker(members: members, selected: $patientIDs)
                }
                Section("Notes") {
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                        .labelsHidden()
                }
            }
            .formStyle(.grouped)
            EditorButtons(canSave: !trimmedName.isEmpty, onCancel: { dismiss() }, onSave: save)
        }
        .frame(width: 460, height: 460)
    }

    private func save() {
        let target: Medication
        if let medication {
            target = medication
        } else {
            target = Medication(name: trimmedName)
            context.insert(target)
        }
        target.name = trimmedName
        target.dosage = dosage.trimmingCharacters(in: .whitespacesAndNewlines)
        target.notes = notes
        target.patients = members.filter { patientIDs.contains($0.persistentModelID) }
        try? context.save()
        dismiss()
    }
}
