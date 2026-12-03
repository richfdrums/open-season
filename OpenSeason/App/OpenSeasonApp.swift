import SwiftData
import SwiftUI

@main
struct OpenSeasonApp: App {
    private let container: ModelContainer

    init() {
        do {
            container = try AppStore.makeContainer(inMemory: AppStore.isRunningTests)
            try DefaultDataSeeder.seedIfNeeded(in: container.mainContext)
        } catch {
            fatalError("OpenSeason could not open its data store: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 820, minHeight: 520)
        }
        .modelContainer(container)

        Settings {
            SettingsView()
        }
        .modelContainer(container)
    }
}
