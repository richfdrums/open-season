import SwiftData
import SwiftUI

struct DoctorsSettingsView: View {
    @Query(sort: \Doctor.name) private var doctors: [Doctor]

    var body: some View {
        ManagedList(
            items: doctors,
            addTitle: "Add a Doctor…",
            emptyTitle: "No Doctors",
            emptySystemImage: "stethoscope",
            itemName: \.name
        ) { doctor in
            VStack(alignment: .leading, spacing: 2) {
                Text(doctor.name).fontWeight(.medium)
                Text([doctor.specialty, PeopleList.names(doctor.patients)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } editor: { doctor in
            DoctorEditor(doctor: doctor)
        }
    }
}

private struct DoctorEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \FamilyMember.sortOrder) private var members: [FamilyMember]

    let doctor: Doctor?

    @State private var name: String
    @State private var specialty: String
    @State private var practice: String
    @State private var location: String
    @State private var notes: String
    @State private var patientIDs: Set<PersistentIdentifier>

    init(doctor: Doctor?) {
        self.doctor = doctor
        _name = State(initialValue: doctor?.name ?? "")
        _specialty = State(initialValue: doctor?.specialty ?? "")
        _practice = State(initialValue: doctor?.practice ?? "")
        _location = State(initialValue: doctor?.location ?? "")
        _notes = State(initialValue: doctor?.notes ?? "")
        _patientIDs = State(initialValue: Set(doctor?.patients.map(\.persistentModelID) ?? []))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Dr. Jane Smith"))
                    HStack {
                        TextField("Type", text: $specialty, prompt: Text("Primary care"))
                        Menu {
                            ForEach(Doctor.commonSpecialties, id: \.self) { option in
                                Button(option) { specialty = option }
                            }
                            Divider()
                            Menu("Surgery") {
                                ForEach(Doctor.surgicalSpecialties, id: \.self) { option in
                                    Button(option) { specialty = option }
                                }
                            }
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    TextField("Practice", text: $practice, prompt: Text("Optional"))
                    TextField("Location", text: $location, prompt: Text("City or address (optional)"))
                }
                Section("Sees") {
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
        .frame(width: 460, height: 520)
    }

    private func save() {
        let target: Doctor
        if let doctor {
            target = doctor
        } else {
            target = Doctor(name: trimmedName, specialty: "")
            context.insert(target)
        }
        target.name = trimmedName
        target.specialty = specialty.trimmingCharacters(in: .whitespacesAndNewlines)
        target.practice = practice.trimmingCharacters(in: .whitespacesAndNewlines)
        target.location = location.trimmingCharacters(in: .whitespacesAndNewlines)
        target.notes = notes
        target.patients = members.filter { patientIDs.contains($0.persistentModelID) }
        try? context.save()
        dismiss()
    }
}
