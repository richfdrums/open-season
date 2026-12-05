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
    private(set) var lastMessage: String?
    private var task: Task<Void, Never>?

    var isRunning: Bool { activeReportID != nil }

    func isRunning(_ report: ComparisonReport) -> Bool {
        activeReportID == report.persistentModelID
    }

    /// Starts lookups for the report.
    /// - `.missingOnly` looks up only items without an answer and merges them in.
    /// - `.all` redoes everything and replaces earlier findings.
    func start(
        report: ComparisonReport,
        context: ModelContext,
        profiles: [AIProviderProfile],
        servers: [MCPServer],
        mode: LookupPlanner.Mode = .missingOnly,
        configOverride: ProviderConfig? = nil,
        defaults: UserDefaults = .standard
    ) {
        guard !isRunning else { return }
        lastError = nil
        lastMessage = nil
        guard let snapshot = report.snapshot else {
            lastError = "This report's data couldn't be read."
            return
        }
        let existing = mode == .all ? nil : report.lookupRun
        let includeDoctors = LookupPlanner.includesDoctors(defaults)
        let work = LookupPlanner.work(for: snapshot, existing: existing, mode: mode, includeDoctors: includeDoctors)
        guard !work.isEmpty else {
            let doctorsWaiting = !includeDoctors
                && !LookupPlanner.work(for: snapshot, existing: existing, mode: mode, includeDoctors: true).isEmpty
            lastMessage = doctorsWaiting
                ? "All medications have been looked up. Doctor lookups are off in Settings → AI."
                : "Everything in this report has already been looked up."
            return
        }
        guard let config = configOverride ?? AITask.lookups.profile(from: profiles, defaults: defaults)?.config() else {
            lastError = "Add an AI provider in Settings → AI first."
            return
        }
        let client: any LLMClient
        do {
            client = try LLMClientFactory.make(config)
        } catch {
            lastError = error.localizedDescription
            return
        }
        let serverConfigs = servers.filter(\.isEnabled).map(\.config)

        activeReportID = report.persistentModelID
        let items = work.reduce(0) { $0 + $1.medications.count + $1.doctors.count }
        log = ["Using \(config.summary). Looking up \(items) item\(items == 1 ? "" : "s") across \(work.count) plan\(work.count == 1 ? "" : "s")."]
        completedPlans = 0
        totalPlans = work.count
        currentPlan = nil

        task = Task { [weak self] in
            await self?.run(report: report, snapshot: snapshot, work: work, existing: existing, config: config,
                            client: client, servers: serverConfigs, context: context)
        }
    }

    func cancel() {
        task?.cancel()
        append("Cancelling…")
    }

    private func run(
        report: ComparisonReport,
        snapshot: ReportSnapshot,
        work: [LookupPlanner.Work],
        existing: LookupRun?,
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

        var run: LookupRun
        if var earlier = existing {
            if !earlier.provider.contains(config.summary) { earlier.provider += ", then \(config.summary)" }
            earlier.updatedAt = .now
            earlier.problems += loaded.problems
            run = earlier
        } else {
            run = LookupRun(provider: config.summary, startedAt: .now, finishedAt: nil, results: [], problems: loaded.problems)
        }

        for item in work {
            if Task.isCancelled { break }
            currentPlan = item.plan.displayName
            let what = [
                item.medications.isEmpty ? nil : "\(item.medications.count) medication\(item.medications.count == 1 ? "" : "s")",
                item.doctors.isEmpty ? nil : "\(item.doctors.count) doctor\(item.doctors.count == 1 ? "" : "s")",
            ].compactMap(\.self).joined(separator: " and ")
            append("Checking \(what) for \(item.plan.displayName)…")
            let job = LookupJob(
                plan: item.plan,
                medications: item.medications,
                doctors: item.doctors,
                zipCode: snapshot.zipCode,
                stateCode: snapshot.stateCode,
                enrollmentType: snapshot.enrollmentType,
                // A marketplace report's FEHB baseline is researched as an FEHB plan.
                market: item.plan.market
            )
            let result = await agent.run(job) { [weak self] line in
                await self?.append(line)
            }
            run = LookupPlanner.merge(result, into: run)
            completedPlans += 1
            if let error = result.error { append("\(item.plan.displayName): \(error)") }
            report.lookupRun = run
            try? context.save()
        }

        run.finishedAt = Task.isCancelled ? run.finishedAt : .now
        report.lookupRun = run
        try? context.save()
        await MCPToolLoader.stop(loaded)
        append(Task.isCancelled ? "Cancelled. Finished plans are saved." : "Done.")
        currentPlan = nil
        activeReportID = nil
        task = nil
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}
