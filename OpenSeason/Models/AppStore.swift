import Foundation
import SwiftData

/// Builds the app's SwiftData container.
enum AppStore {
    static var schema: Schema {
        Schema([
            Household.self,
            FamilyMember.self,
            Doctor.self,
            Medication.self,
            ComparisonReport.self,
            AIProviderProfile.self,
            MCPServer.self,
            FindingOverride.self,
        ])
    }

    /// True when the process is hosting unit tests, so tests never touch the real store.
    static var isRunningTests: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
    }

    /// The on-disk store lives in `~/Library/Application Support/OpenSeason/`.
    static var storeURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "OpenSeason", directoryHint: .isDirectory)
            .appending(path: "OpenSeason.store")
    }

    static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            configuration = ModelConfiguration(schema: schema, url: storeURL)
        }
        return try ModelContainer(for: schema, configurations: configuration)
    }
}
