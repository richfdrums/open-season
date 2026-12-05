import SwiftData
import SwiftUI

struct FamilySettingsView: View {
    @Query(sort: \FamilyMember.sortOrder) private var members: [FamilyMember]

    var body: some View {
        ManagedList(
            items: members,
            addTitle: "Add Family Member…",
            emptyTitle: "No Family Members",
            emptySystemImage: "person.3",
            itemName: \.name
        ) { member in
            HStack {
                Text(member.name).fontWeight(.medium)
                Spacer()
                Text("\(member.relationship.displayName), age \(member.age(in: CalendarYear.current))")
                    .foregroundStyle(.secondary)
            }
        } editor: { member in
            FamilyMemberEditor(
                member: member,
                nextSortOrder: (members.map(\.sortOrder).max() ?? -1) + 1
            )
        }
    }
}

private struct FamilyMemberEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let member: FamilyMember?
    let nextSortOrder: Int

    @State private var name: String
    @State private var relationship: FamilyRelationship
    @State private var age: Int

    init(member: FamilyMember?, nextSortOrder: Int) {
        self.member = member
        self.nextSortOrder = nextSortOrder
        _name = State(initialValue: member?.name ?? "")
        _relationship = State(initialValue: member?.relationship ?? .child)
        _age = State(initialValue: member?.age(in: CalendarYear.current) ?? 0)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $name)
                Picker("Relationship", selection: $relationship) {
                    ForEach(FamilyRelationship.allCases) { relationship in
                        Text(relationship.displayName).tag(relationship)
                    }
                }
                Stepper(value: $age, in: 0...120) {
                    LabeledContent("Age", value: "\(age)")
                }
            }
            .formStyle(.grouped)
            EditorButtons(canSave: !trimmedName.isEmpty, onCancel: { dismiss() }, onSave: save)
        }
        .frame(width: 400)
    }

    private func save() {
        let birthYear = CalendarYear.current - age
        if let member {
            member.name = trimmedName
            member.relationship = relationship
            member.birthYear = birthYear
        } else {
            context.insert(
                FamilyMember(
                    name: trimmedName,
                    relationship: relationship,
                    birthYear: birthYear,
                    sortOrder: nextSortOrder
                )
            )
        }
        try? context.save()
        dismiss()
    }
}
