import SwiftUI

/// Searches Virginia's Insurance Marketplace provider directory so the family can match a doctor once.
struct MarketplaceDoctorSearch: View {
    let zip: String
    let onChoose: (MarketplaceProvider) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(CatalogStore.self) private var store

    @State private var query: String
    @State private var miles = 10
    @State private var results: [MarketplaceProvider] = []
    @State private var selection: MarketplaceProvider.ID?
    @State private var message: String?
    @State private var isSearching = false

    init(initialQuery: String, zip: String, onChoose: @escaping (MarketplaceProvider) -> Void) {
        self.zip = zip
        self.onChoose = onChoose
        // The directory search matches names, not titles.
        let name = initialQuery.replacingOccurrences(of: #"^(dr\.?|doctor)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        _query = State(initialValue: name)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Doctor's name", text: $query, prompt: Text("Jane Smith"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Picker("Within", selection: $miles) {
                    ForEach([5, 10, 25, 50], id: \.self) { Text("\($0) miles").tag($0) }
                }
                .fixedSize()
                Button("Search") { Task { await search() } }
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
            }
            .padding()

            List(results, selection: $selection) { provider in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(provider.name).fontWeight(.medium)
                        Spacer()
                        if let distance = provider.distance {
                            Text(distance.formatted(.number.precision(.fractionLength(1))) + " mi")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if !provider.specialties.isEmpty {
                        Text(provider.specialties.joined(separator: ", ")).font(.caption)
                    }
                    ForEach(provider.addresses, id: \.self) { address in
                        Text(address).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                .tag(provider.id)
            }
            .overlay {
                if isSearching {
                    ProgressView("Searching the marketplace's directory…")
                } else if let message {
                    ContentUnavailableView("No Doctors", systemImage: "stethoscope", description: Text(message))
                }
            }

            Text("Searches the marketplace's directory near ZIP \(zip). Only the doctor's name and your ZIP code are sent.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            EditorButtons(
                canSave: selection != nil,
                saveTitle: "Use This Doctor",
                onCancel: { dismiss() },
                onSave: {
                    if let chosen = results.first(where: { $0.id == selection }) { onChoose(chosen) }
                    dismiss()
                }
            )
        }
        .frame(width: 580, height: 540)
        .task { await search() }
    }

    private func search() async {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            results = try await store.marketplaceClient.searchDoctors(name: name, zip: zip, miles: miles)
            selection = results.count == 1 ? results[0].id : nil
            message = results.isEmpty ? "No one named “\(name)” within \(miles) miles of \(zip). Try the last name only, or a wider distance." : nil
        } catch {
            results = []
            message = error.localizedDescription
        }
    }
}
