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
}
