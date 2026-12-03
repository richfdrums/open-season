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

    init(planKey: String, kind: FindingKind, itemName: String, status: TriState, note: String = "", updatedAt: Date = .now) {
        self.planKey = planKey
        self.kindRaw = kind.rawValue
        self.itemName = itemName
        self.statusRaw = status.rawValue
        self.note = note
        self.updatedAt = updatedAt
    }

    var value: OverrideValue {
        OverrideValue(planKey: planKey, kind: FindingKind(rawValue: kindRaw) ?? .medication, itemName: itemName,
                      status: TriState(rawValue: statusRaw) ?? .unknown, note: note)
    }
}

struct OverrideValue: Codable, Sendable, Hashable {
    let planKey: String
    let kind: FindingKind
    let itemName: String
    let status: TriState
    let note: String

    func matches(planKey: String, kind: FindingKind, itemName: String) -> Bool {
        self.planKey == planKey && self.kind == kind && self.itemName.lowercased() == itemName.lowercased()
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
            var finding = result?.doctors.first { $0.doctor.lowercased() == entry.name.lowercased() }
                ?? .notFound(entry.name, note: run == nil ? "Not checked yet." : "Not checked for this plan.", checkURL: checkURL)
            if let override = overrides.first(where: { $0.matches(planKey: plan.key, kind: .doctor, itemName: entry.name) }) {
                finding.inNetwork = override.status
                finding.userConfirmed = true
                finding.userNote = override.note.nonEmpty
            }
            return finding
        }
        return ResolvedFindings(medications: medications, doctors: doctors)
    }
}
