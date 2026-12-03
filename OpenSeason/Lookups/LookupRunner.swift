import Foundation
import Observation
import SwiftData

/// Runs AI lookups for one report at a time, plan by plan, saving results as it goes.
@MainActor
@Observable
final class LookupRunner {
    private(set) var activeReportID: PersistentIdentifier?
    private(set) var log: [String] = []
    private(set) var currentPlan: String?
    private(set) var completedPlans = 0
    private(set) var totalPlans = 0
    private(set) var lastError: String?
    private var task: Task<Void, Never>?

    var isRunning: Bool { activeReportID != nil }

    func isRunning(_ report: ComparisonReport) -> Bool {
        activeReportID == report.persistentModelID
    }

    /// Starts lookups for every plan in the report. Results replace earlier lookups.
    func start(
        report: ComparisonReport,
        context: ModelContext,
        profiles: [AIProviderProfile],
        servers: [MCPServer],
        defaults: UserDefaults = .standard
    ) {
        guard !isRunning else { return }
        lastError = nil
        guard let snapshot = report.snapshot else {
            lastError = "This report's data couldn't be read."
            return
        }
        guard let profile = AITask.lookups.profile(from: profiles, defaults: defaults) else {
            lastError = "Add an AI provider in Settings → AI first."
            return
        }
        let config = profile.config()
        let client: any LLMClient
        do {
            client = try LLMClientFactory.make(config)
        } catch {
            lastError = error.localizedDescription
            return
        }
        let serverConfigs = servers.filter(\.isEnabled).map(\.config)

        activeReportID = report.persistentModelID
        log = ["Using \(config.summary)."]
        completedPlans = 0
        totalPlans = snapshot.plans.count
        currentPlan = nil

        task = Task { [weak self] in
            await self?.run(report: report, snapshot: snapshot, config: config, client: client,
                            servers: serverConfigs, context: context)
        }
    }

    func cancel() {
        task?.cancel()
        append("Cancelling…")
    }

    private func run(
        report: ComparisonReport,
        snapshot: ReportSnapshot,
        config: ProviderConfig,
        client: any LLMClient,
        servers: [MCPServerConfig],
        context: ModelContext
    ) async {
        if !servers.isEmpty { append("Starting search tools…") }
        let loaded = await MCPToolLoader.load(servers)
        for problem in loaded.problems { append("Search tool problem: \(problem)") }

        let store = DocumentStore(renderer: { url in try await WebPageRenderer.render(url) })
        let agent = LookupAgent(
            client: client,
            store: store,
            extraTools: loaded.tools,
            trimHistory: config.kind != .anthropic,
            effort: "high"
        )
        var run = LookupRun(provider: config.summary, startedAt: .now, finishedAt: nil, results: [], problems: loaded.problems)

        for plan in snapshot.plans {
            if Task.isCancelled { break }
            currentPlan = plan.displayName
            append("Checking \(plan.displayName)…")
            let job = LookupJob(
                plan: plan,
                medications: snapshot.medications.map { MedicationQuery(name: $0.name, dosage: $0.dosage) },
                doctors: snapshot.doctors.map {
                    DoctorQuery(name: $0.name, specialty: $0.specialty, practice: $0.practice, location: $0.location)
                },
                zipCode: snapshot.zipCode,
                stateCode: snapshot.stateCode,
                enrollmentType: snapshot.enrollmentType
            )
            let result = await agent.run(job) { [weak self] line in
                await self?.append(line)
            }
            run.results.append(result)
            completedPlans += 1
            if let error = result.error { append("\(plan.displayName): \(error)") }
            report.lookupRun = run
            try? context.save()
        }

        run.finishedAt = Task.isCancelled ? nil : .now
        report.lookupRun = run
        try? context.save()
        await MCPToolLoader.stop(loaded)
        append(Task.isCancelled ? "Cancelled." : "Done.")
        currentPlan = nil
        activeReportID = nil
        task = nil
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}
