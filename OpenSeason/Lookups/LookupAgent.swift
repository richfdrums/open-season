import Foundation

/// Collects findings during one plan's lookup and checks them.
actor FindingsCollector {
    let job: LookupJob
    let store: DocumentStore
    private(set) var medications: [String: MedicationFinding] = [:]
    private(set) var doctors: [String: DoctorFinding] = [:]

    init(job: LookupJob, store: DocumentStore) {
        self.job = job
        self.store = store
    }

    var missing: [String] {
        job.medications.map(\.name).filter { medications[$0.lowercased()] == nil }
            + job.doctors.map(\.name).filter { doctors[$0.lowercased()] == nil }
    }

    func recordMedication(_ arguments: JSONValue) async -> ToolOutput {
        let name = arguments["medication"]?.stringValue ?? ""
        guard let query = job.medications.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            return .error("Unknown medication \"\(name)\". Use one of: \(job.medications.map(\.name).joined(separator: ", ")).")
        }
        var finding = MedicationFinding(
            medication: query.name,
            covered: TriState(arguments["covered"]),
            tier: arguments["tier"]?.stringValue?.nonEmpty,
            tierNumber: arguments["tier_number"]?.numberValue.map { Int($0) }.flatMap { (0...9).contains($0) ? $0 : nil },
            priorAuthorization: TriState(arguments["prior_authorization"]),
            stepTherapy: TriState(arguments["step_therapy"]),
            quantityLimit: TriState(arguments["quantity_limit"]),
            memberCostPerFill: arguments["member_cost_per_fill"]?.numberValue.flatMap { $0 >= 0 ? Decimal($0) : nil },
            costNote: arguments["cost_note"]?.stringValue?.nonEmpty,
            alternatives: arguments["alternatives"]?.stringValue?.nonEmpty,
            sourceURL: arguments["source_url"]?.stringValue?.nonEmpty,
            sourceQuote: arguments["source_quote"]?.stringValue?.nonEmpty,
            confidence: Confidence(arguments["confidence"]),
            notes: arguments["notes"]?.stringValue ?? "",
            validationNote: nil
        )
        let check = await checkSource(url: finding.sourceURL, quote: finding.sourceQuote, confidence: finding.confidence)
        finding.confidence = check.confidence
        finding.validationNote = check.note
        medications[query.name.lowercased()] = finding
        return .ok(receipt(for: query.name, check: check))
    }

    func recordDoctor(_ arguments: JSONValue) async -> ToolOutput {
        let name = arguments["doctor"]?.stringValue ?? ""
        guard let query = job.doctors.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            return .error("Unknown doctor \"\(name)\". Use one of: \(job.doctors.map(\.name).joined(separator: ", ")).")
        }
        var finding = DoctorFinding(
            doctor: query.name,
            inNetwork: TriState(arguments["in_network"]),
            details: arguments["details"]?.stringValue ?? "",
            sourceURL: arguments["source_url"]?.stringValue?.nonEmpty,
            sourceQuote: arguments["source_quote"]?.stringValue?.nonEmpty,
            checkURL: arguments["check_url"]?.stringValue?.nonEmpty ?? job.plan.providerDirectoryURL.webURL?.absoluteString,
            confidence: Confidence(arguments["confidence"]),
            validationNote: nil
        )
        let check = await checkSource(url: finding.sourceURL, quote: finding.sourceQuote, confidence: finding.confidence)
        finding.confidence = check.confidence
        finding.validationNote = check.note
        doctors[query.name.lowercased()] = finding
        return .ok(receipt(for: query.name, check: check))
    }

    struct SourceCheck {
        let confidence: Confidence
        let note: String?
    }

    /// "verified" needs a source the agent fetched in this run, containing the quote.
    func checkSource(url: String?, quote: String?, confidence: Confidence) async -> SourceCheck {
        guard confidence == .verified else { return SourceCheck(confidence: confidence, note: nil) }
        guard let url else {
            return SourceCheck(confidence: .likely, note: "Marked verified without a source URL; downgraded to likely.")
        }
        guard let document = await store.wasFetched(url) else {
            return SourceCheck(confidence: .likely, note: "The source wasn't read during the lookup; downgraded to likely.")
        }
        let cleanQuote = quote.map(Self.stripSearchMarkers)
        guard let cleanQuote, Self.squash(document.text).contains(Self.squash(cleanQuote)), Self.squash(cleanQuote).count >= 8 else {
            return SourceCheck(confidence: .likely, note: "The quote wasn't found in the source; downgraded to likely.")
        }
        return SourceCheck(confidence: .verified, note: nil)
    }

    /// Removes "[Page N]" markers that search_document adds (they aren't in the document text next to the quote).
    static func stripSearchMarkers(_ quote: String) -> String {
        quote.replacingOccurrences(of: #"\[Page \d+\]"#, with: " ", options: .regularExpression)
    }

    /// Lowercase, letters and digits only, so line breaks, spacing and ellipses don't matter.
    static func squash(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private func receipt(for name: String, check: SourceCheck) -> String {
        var text = "Recorded \(name) (\(check.confidence.rawValue))."
        if let note = check.note { text += " Note: \(note) To keep \"verified\", quote the exact words from a document you fetched." }
        let remaining = missing
        text += remaining.isEmpty ? " All items are recorded." : " Still to record: \(remaining.joined(separator: ", "))."
        return text
    }

    /// Final findings in the job's order; anything not recorded becomes "unknown".
    func results(note: String) -> (medications: [MedicationFinding], doctors: [DoctorFinding]) {
        let checkURL = job.plan.providerDirectoryURL.webURL?.absoluteString
        return (
            job.medications.map { medications[$0.name.lowercased()] ?? .notFound($0.name, note: note) },
            job.doctors.map { doctors[$0.name.lowercased()] ?? .notFound($0.name, note: note, checkURL: checkURL) }
        )
    }
}

struct RecordMedicationTool: AgentTool {
    let collector: FindingsCollector
    static let name = "record_medication_finding"

    var definition: LLMToolDefinition {
        LLMToolDefinition(
            name: Self.name,
            description: "Record what you found about one medication for this plan. Call exactly once per medication.",
            parameters: ToolSchema.object([
                "medication": ToolSchema.string("The medication name exactly as listed in the task."),
                "covered": ToolSchema.enumeration(["yes", "no", "unknown"], "Is it on the plan's drug list?"),
                "tier": ToolSchema.nullableString("The plan's tier name for this drug, e.g. \"Tier 4 – Preferred specialty\"."),
                "tier_number": ToolSchema.nullableInteger("Tier number 0–5 if the plan numbers its tiers."),
                "prior_authorization": ToolSchema.enumeration(["yes", "no", "unknown"], "Is prior approval required?"),
                "step_therapy": ToolSchema.enumeration(["yes", "no", "unknown"], "Must other drugs be tried first?"),
                "quantity_limit": ToolSchema.enumeration(["yes", "no", "unknown"], "Is there a quantity limit?"),
                "member_cost_per_fill": ToolSchema.nullableNumber("Dollars the member pays per fill, ONLY if a plan document states it."),
                "cost_note": ToolSchema.nullableString("How the member's cost works, e.g. \"35% coinsurance, max $350 per 30-day fill\"."),
                "alternatives": ToolSchema.nullableString("Covered alternatives, if the drug is not covered or is restricted."),
                "source_url": ToolSchema.nullableString("URL of the document that supports this finding."),
                "source_quote": ToolSchema.nullableString("Exact short quote copied from that document."),
                "confidence": ToolSchema.enumeration(["verified", "likely", "unknown"], "verified = an official plan document you fetched states it."),
                "notes": ToolSchema.string("Anything else the family should know (short)."),
            ], required: ["medication", "covered", "tier", "tier_number", "prior_authorization", "step_therapy",
                          "quantity_limit", "member_cost_per_fill", "cost_note", "alternatives", "source_url",
                          "source_quote", "confidence", "notes"])
        )
    }

    func run(_ arguments: JSONValue) async -> ToolOutput { await collector.recordMedication(arguments) }
}

struct RecordDoctorTool: AgentTool {
    let collector: FindingsCollector
    static let name = "record_doctor_finding"

    var definition: LLMToolDefinition {
        LLMToolDefinition(
            name: Self.name,
            description: "Record what you found about one doctor for this plan. Call exactly once per doctor.",
            parameters: ToolSchema.object([
                "doctor": ToolSchema.string("The doctor's name exactly as listed in the task."),
                "in_network": ToolSchema.enumeration(["yes", "no", "unknown"], "Is the doctor in this plan's network?"),
                "details": ToolSchema.string("What you found or why you couldn't confirm it (short)."),
                "source_url": ToolSchema.nullableString("URL of the document that supports this finding."),
                "source_quote": ToolSchema.nullableString("Exact short quote copied from that document."),
                "check_url": ToolSchema.nullableString("A page where the family can check this themselves."),
                "confidence": ToolSchema.enumeration(["verified", "likely", "unknown"], "verified = an official plan source you fetched states it."),
            ], required: ["doctor", "in_network", "details", "source_url", "source_quote", "check_url", "confidence"])
        )
    }

    func run(_ arguments: JSONValue) async -> ToolOutput { await collector.recordDoctor(arguments) }
}

/// Runs the lookup for one plan: the model reads plan documents with tools and records findings.
struct LookupAgent: Sendable {
    let client: any LLMClient
    let store: DocumentStore
    var extraTools: [any AgentTool] = []
    var maxTurns = 30
    /// Replace old tool output with a placeholder to save context. Off for providers whose
    /// history must stay unchanged (Anthropic thinking blocks).
    var trimHistory = true
    var keepRecentToolResults = 4
    var effort: String? = "high"

    func run(_ job: LookupJob, progress: @Sendable (String) async -> Void = { _ in }) async -> PlanLookupResult {
        let startedAt = Date.now
        let collector = FindingsCollector(job: job, store: store)
        let toolBox = ToolBox([
            FetchURLTool(store: store),
            SearchDocumentTool(store: store),
            RecordMedicationTool(collector: collector),
            RecordDoctorTool(collector: collector),
        ] + extraTools)

        var messages: [LLMMessage] = [.user(LookupPrompts.task(job))]
        let sessionID = "openseason-\(UUID().uuidString)"
        var usage = LLMUsage()
        var model = ""
        var turns = 0
        var nudges = 0
        var log: [String] = []
        var errorMessage: String?

        func note(_ line: String) async {
            log.append(line)
            await progress(line)
        }

        while turns < maxTurns {
            if Task.isCancelled {
                errorMessage = "Cancelled."
                break
            }
            turns += 1
            let request = LLMRequest(
                system: LookupPrompts.system(for: job.market),
                messages: trimHistory ? Self.trimmed(messages, keep: keepRecentToolResults) : messages,
                tools: toolBox.definitions,
                maxTokens: 16_000,
                effort: effort,
                sessionID: sessionID
            )
            let response: LLMResponse
            do {
                response = try await client.send(request)
            } catch {
                errorMessage = error.localizedDescription
                await note("Stopped: \(error.localizedDescription)")
                break
            }
            usage = usage + response.usage
            model = response.model
            messages.append(.assistant(response.turn))

            if response.stopReason == .refusal {
                errorMessage = "The model declined the request."
                break
            }
            if response.turn.toolCalls.isEmpty {
                let missing = await collector.missing
                if missing.isEmpty { break }
                guard nudges < 2 else {
                    await note("The model stopped before recording: \(missing.joined(separator: ", ")).")
                    break
                }
                nudges += 1
                messages.append(.user(LookupPrompts.nudge(missing: missing)))
                continue
            }

            for call in response.turn.toolCalls {
                await note("\(job.plan.displayName): \(Self.describe(call))")
            }
            let results = await Self.execute(response.turn.toolCalls, with: toolBox)
            messages.append(.toolResults(results))

            let missing = await collector.missing
            if missing.isEmpty {
                await note("\(job.plan.displayName): all items recorded.")
                break
            }
            // Near the step limit, ask the model to record what it has rather than keep reading.
            let remaining = maxTurns - turns
            if remaining == 3 || remaining == 1 {
                messages.append(.user(LookupPrompts.wrapUp(remainingSteps: remaining, missing: missing)))
            }
        }
        if turns >= maxTurns, errorMessage == nil, await !collector.missing.isEmpty {
            await note("Reached the limit of \(maxTurns) steps.")
        }

        let notFound = errorMessage.map { "Lookup stopped early: \($0)" } ?? "Not found during the lookup."
        let findings = await collector.results(note: notFound)
        return PlanLookupResult(
            planKey: job.plan.key, planName: job.plan.displayName,
            medications: findings.medications, doctors: findings.doctors,
            model: model, usage: usage, turns: turns,
            startedAt: startedAt, finishedAt: .now, error: errorMessage, log: log
        )
    }

    /// Runs tool calls in parallel and returns results in call order.
    static func execute(_ calls: [LLMToolCall], with toolBox: ToolBox) async -> [LLMToolResult] {
        await withTaskGroup(of: (Int, LLMToolResult).self) { group in
            for (index, call) in calls.enumerated() {
                group.addTask {
                    let output = await toolBox.run(call)
                    return (index, LLMToolResult(callID: call.id, name: call.name, content: output.content, isError: output.isError))
                }
            }
            var results: [(Int, LLMToolResult)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Keeps the newest tool results; older ones become a short placeholder.
    static func trimmed(_ messages: [LLMMessage], keep: Int) -> [LLMMessage] {
        let toolIndexes = messages.indices.filter { if case .toolResults = messages[$0] { true } else { false } }
        let old = Set(toolIndexes.dropLast(keep))
        guard !old.isEmpty else { return messages }
        return messages.enumerated().map { index, message in
            guard old.contains(index), case .toolResults(let results) = message else { return message }
            return .toolResults(results.map { result in
                guard result.content.count > 400, !result.name.hasPrefix("record_") else { return result }
                return LLMToolResult(callID: result.callID, name: result.name,
                                     content: "[Earlier output removed to save space. Fetch or search again if you need it.]",
                                     isError: result.isError)
            })
        }
    }

    static func describe(_ call: LLMToolCall) -> String {
        switch call.name {
        case "fetch_url": "reading \(call.arguments["url"]?.stringValue ?? "a page")"
        case "search_document": "searching for “\(call.arguments["query"]?.stringValue ?? "")”"
        case RecordMedicationTool.name: "recorded \(call.arguments["medication"]?.stringValue ?? "a medication")"
        case RecordDoctorTool.name: "recorded \(call.arguments["doctor"]?.stringValue ?? "a doctor")"
        default: "using \(call.name)"
        }
    }
}

enum LookupPrompts {
    static func system(for market: Market) -> String { """
    You research \(market.programName) plans for one family. You check one plan at a time: \
    whether the family's medications are covered (and how), and whether their doctors are in the plan's network.

    Rules:
    - Use only information from documents you fetch with the tools. Never rely on memory for coverage, tiers, \
    prices, or network status: these change every year, and this is for plan year 2027.
    - Start with the plan's official drug list (formulary) and provider directory links given in the task. Follow \
    links from those pages to find the current drug list document. Use search_document to find each medication \
    by brand name and by generic name.
    - Call record_medication_finding exactly once for each medication and record_doctor_finding exactly once for \
    each doctor. Use the names exactly as given.
    - confidence "verified" only when an official plan document you fetched states it. Include an exact short \
    quote copied from that document (for example the drug's line in the drug list). Use "likely" for indirect \
    evidence. Use "unknown" when you could not find it. Unknown is better than a guess.
    - Provider directories are often interactive search tools you cannot operate. If you cannot confirm a doctor, \
    record "unknown", explain briefly, and give check_url so the family can look it up.
    - Busy pages have many links; call fetch_url with links_containing (for example "pdf" or "formulary") to see \
    the ones you need. Only fetch URLs you have actually seen in a page or the task; never guess one.
    - search_document looks inside ONE document. Give it a single drug name (brand, then generic), not a sentence.
    - The "drug list" link may be an interactive lookup tool rather than a list. If so, look through its links     and the plan's pharmacy pages for a downloadable drug list (formulary), usually a PDF with the year in its     name. Plans often have separate lists for each option (for example Standard vs. Basic).
    - If a web search tool is available, you may use it to find the plan's \(OPMSource.planYear) drug list. Prefer     the plan's own website over third-party sites.
    - Be efficient: prefer search_document over reading whole documents. Stop when everything is recorded.
    """ }

    static func task(_ job: LookupJob) -> String {
        let plan = job.plan
        let source = job.market.dataSource
        var lines = [
            "Plan: \(plan.displayName) (\(plan.planName))",
            plan.identityLine(for: job.enrollmentType),
            "Plan type: \(plan.networkType), \(plan.optionType). Plan year 2027. Family lives in ZIP \(job.zipCode) (\(job.stateCode)).",
            "",
            "Official links from \(source)'s plan data:",
            "- Drug list / pharmacy: \(plan.formularyURL.webURL?.absoluteString ?? "not given")",
            "- Provider directory: \(plan.providerDirectoryURL.webURL?.absoluteString ?? "not given")",
            "- Summary of benefits: \(plan.sbcURL.webURL?.absoluteString ?? "not given")",
            "- \(plan.marketplace == nil ? "Plan website" : "Plan brochure"): \(plan.carrierURL.webURL?.absoluteString ?? "not given")",
        ]
        let tiers = plan.terms(for: job.enrollmentType).drugTiers
        if !tiers.isEmpty {
            lines.append("")
            lines.append("The plan's drug tiers (from \(source)):")
            lines += tiers.map { "- Tier \($0.tier): \($0.description)" }
        }
        lines.append("")
        if job.medications.isEmpty {
            lines.append("Medications: none.")
        } else {
            lines.append("Medications to check:")
            lines += job.medications.map { "- \($0.name)" + ($0.dosage.isEmpty ? "" : " (\($0.dosage))") }
        }
        lines.append("")
        if job.doctors.isEmpty {
            lines.append("Doctors: none.")
        } else {
            lines.append("Doctors to check:")
            lines += job.doctors.map { doctor in
                "- \(doctor.name)" + [doctor.specialty, doctor.practice, doctor.location]
                    .filter { !$0.isEmpty }.map { ", \($0)" }.joined()
            }
        }
        return lines.joined(separator: "\n")
    }

    static func wrapUp(remainingSteps: Int, missing: [String]) -> String {
        "You have \(remainingSteps) step\(remainingSteps == 1 ? "" : "s") left. Stop researching and record findings now for: "
            + "\(missing.joined(separator: ", ")). Use what you have already read; use confidence \"unknown\" where you found nothing."
    }

    static func nudge(missing: [String]) -> String {
        "You have not recorded findings for: \(missing.joined(separator: ", ")). Record each one now with the record tools. "
            + "If you could not find something, record it with confidence \"unknown\" and say why."
    }
}

extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
