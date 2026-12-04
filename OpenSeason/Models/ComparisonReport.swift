import Foundation
import SwiftData

/// A saved comparison report. The Markdown is what the user sees; the snapshot
/// holds the inputs it was built from (for AI chat and re-runs later).
@Model
final class ComparisonReport {
    var title: String
    var createdAt: Date
    var planYear: Int
    var baselinePlanKey: String
    var planKeys: [String]
    var markdown: String
    @Attribute(.externalStorage) var snapshotData: Data
    /// JSON-encoded `LookupRun`; nil until AI lookups run.
    @Attribute(.externalStorage) var lookupData: Data?
    /// JSON-encoded `ReportNarrative`; nil until an AI summary is written.
    @Attribute(.externalStorage) var narrativeData: Data?

    init(snapshot: ReportSnapshot, markdown: String) throws {
        self.title = snapshot.title
        self.createdAt = snapshot.createdAt
        self.planYear = snapshot.planYear
        self.baselinePlanKey = snapshot.baselinePlanKey
        self.planKeys = snapshot.plans.map(\.key)
        self.markdown = markdown
        self.snapshotData = try JSONEncoder().encode(snapshot)
    }

    var snapshot: ReportSnapshot? {
        try? JSONDecoder().decode(ReportSnapshot.self, from: snapshotData)
    }

    var narrative: ReportNarrative? {
        get { narrativeData.flatMap { try? JSONDecoder().decode(ReportNarrative.self, from: $0) } }
        set { narrativeData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    var lookupRun: LookupRun? {
        get { lookupData.flatMap { try? JSONDecoder().decode(LookupRun.self, from: $0) } }
        set { lookupData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }
}
