import Foundation
import SwiftData

enum FindingKind: String, Codable, Sendable, Hashable {
    case medication
    case doctor
}

/// The family's own answer for one plan and one medication or doctor (e.g. "Dr. Lee is in
/// network for Kaiser — I called"). Applies to every report, and wins over AI findings.
@Model
final class FindingOverride {
    var planKey: String
    var kindRaw: String
    var itemName: String
    var statusRaw: String
    var note: String
    var updatedAt: Date
    /// The plan's `networkGroup` when the answer was set; doctor answers apply to the whole group.
    var networkGroup: String?

    init(planKey: String, kind: FindingKind, itemName: String, status: TriState, note: String = "",
         updatedAt: Date = .now, networkGroup: String? = nil) {
        self.planKey = planKey
        self.networkGroup = networkGroup
        self.kindRaw = kind.rawValue
        self.itemName = itemName
        self.statusRaw = status.rawValue
        self.note = note
        self.updatedAt = updatedAt
    }

    var value: OverrideValue {
        OverrideValue(planKey: planKey, kind: FindingKind(rawValue: kindRaw) ?? .medication, itemName: itemName,
                      status: TriState(rawValue: statusRaw) ?? .unknown, note: note, networkGroup: networkGroup)
    }
}

struct OverrideValue: Codable, Sendable, Hashable {
    let planKey: String
    let kind: FindingKind
    let itemName: String
    let status: TriState
    let note: String
    var networkGroup: String? = nil

    func matches(planKey: String, kind: FindingKind, itemName: String) -> Bool {
        self.planKey == planKey && self.kind == kind && self.itemName.lowercased() == itemName.lowercased()
    }

    /// A doctor answer set for another option on the same network. Answers saved before
    /// groups were stored fall back to the report's own plans.
    func sharesNetwork(with plan: CatalogPlan, snapshot: ReportSnapshot, itemName: String) -> Bool {
        guard kind == .doctor, planKey != plan.key, self.itemName.lowercased() == itemName.lowercased() else { return false }
        let group = networkGroup ?? snapshot.plans.first { $0.key == planKey }?.networkGroup
        return group == plan.networkGroup
    }
}

/// Findings for one plan with the family's overrides applied.
struct ResolvedFindings: Sendable {
    var medications: [MedicationFinding]
    var doctors: [DoctorFinding]

    static func resolve(plan: CatalogPlan, snapshot: ReportSnapshot, run: LookupRun?, overrides: [OverrideValue]) -> ResolvedFindings {
        let result = run?.result(for: plan.key)
        let checkURL = plan.providerDirectoryURL.webURL?.absoluteString

        let medications = snapshot.medications.map { entry -> MedicationFinding in
            var finding = result?.medications.first { $0.medication.lowercased() == entry.name.lowercased() }
                ?? .notFound(entry.name, note: run == nil ? "Not checked yet." : "Not checked for this plan.")
            if let override = overrides.first(where: { $0.matches(planKey: plan.key, kind: .medication, itemName: entry.name) }) {
                finding.covered = override.status
                finding.userConfirmed = true
                finding.userNote = override.note.nonEmpty
            }
            return finding
        }
        let doctors = snapshot.doctors.map { entry -> DoctorFinding in
            // The marketplace's own directory answer beats an AI finding; the family's answer beats both.
            var finding = snapshot.marketplaceStatus(of: entry, on: plan).map { .marketplace(entry.name, status: $0, checkURL: checkURL) }
                ?? result?.doctors.first { $0.doctor.lowercased() == entry.name.lowercased() }
                ?? .notFound(entry.name, note: run == nil ? "Not checked yet." : "Not checked for this plan.", checkURL: checkURL)
            let exact = overrides.first { $0.matches(planKey: plan.key, kind: .doctor, itemName: entry.name) }
            if let override = exact ?? overrides.first(where: { $0.sharesNetwork(with: plan, snapshot: snapshot, itemName: entry.name) }) {
                finding.inNetwork = override.status
                finding.userConfirmed = true
                finding.userNote = override.note.nonEmpty
                if exact == nil {
                    finding.sharedFrom = snapshot.plans.first { $0.key == override.planKey }?.optionName ?? "another option"
                }
            }
            return finding
        }
        return ResolvedFindings(medications: medications, doctors: doctors)
    }
}
