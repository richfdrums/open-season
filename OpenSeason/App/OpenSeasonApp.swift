import SwiftData
import SwiftUI

@main
struct OpenSeasonApp: App {
    private let container: ModelContainer
    @State private var catalogStore: CatalogStore
    @State private var lookupRunner = LookupRunner()

    init() {
        do {
            container = try AppStore.makeContainer(inMemory: AppStore.isRunningTests)
            try DefaultDataSeeder.seedIfNeeded(in: container.mainContext)
        } catch {
            fatalError("OpenSeason could not open its data store: \(error)")
        }
        // Tests get a throwaway catalog directory, so they never touch the real cache.
        let catalogDirectory = AppStore.isRunningTests
            ? URL.temporaryDirectory.appending(path: "OpenSeasonTests-\(UUID().uuidString)")
            : CatalogStore.defaultDirectory
        _catalogStore = State(initialValue: CatalogStore(directory: catalogDirectory))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 960, minHeight: 560)
                .task { await catalogStore.load() }
        }
        .modelContainer(container)
        .environment(catalogStore)
        .environment(lookupRunner)

        Settings {
            SettingsView()
                .task { await catalogStore.load() }
        }
        .modelContainer(container)
        .environment(catalogStore)
        .environment(lookupRunner)
    }
}
