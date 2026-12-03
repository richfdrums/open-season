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
                Text([medication.dosage, "\(medication.fillsPerYear) fills/yr", PeopleList.names(medication.patients)]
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
    @State private var fillsPerYear: Int
    @State private var pricePerFill: Double
    @State private var patientIDs: Set<PersistentIdentifier>

    init(medication: Medication?) {
        self.medication = medication
        _name = State(initialValue: medication?.name ?? "")
        _dosage = State(initialValue: medication?.dosage ?? "")
        _notes = State(initialValue: medication?.notes ?? "")
        _fillsPerYear = State(initialValue: medication?.fillsPerYear ?? 12)
        _pricePerFill = State(initialValue: medication?.pricePerFill ?? 0)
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
                Section {
                    Stepper(value: $fillsPerYear, in: 0...52) {
                        LabeledContent("Fills per year", value: "\(fillsPerYear)")
                    }
                    TextField("Price per fill", value: $pricePerFill, format: .currency(code: "USD"))
                } header: {
                    Text("Cost")
                } footer: {
                    Text("Price per fill is the price before insurance (leave $0 if unknown). It's only used for plans that charge a percentage (coinsurance) for this drug.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        .frame(width: 480, height: 600)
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
        target.fillsPerYear = fillsPerYear
        target.pricePerFill = max(0, pricePerFill)
        target.patients = members.filter { patientIDs.contains($0.persistentModelID) }
        try? context.save()
        dismiss()
    }
}
