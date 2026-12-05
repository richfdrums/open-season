import Foundation

/// Writes the comparison report as Markdown (GitHub-flavored tables). Deterministic: the
/// same snapshot, lookups and overrides always give the same report.
enum ReportComposer {
    /// Inputs after lookups and overrides are applied.
    struct Context {
        var snapshot: ReportSnapshot
        let lookups: LookupRun?
        let findings: [String: ResolvedFindings]
        let hasOverrides: Bool
        /// True when some doctor's network status comes from the marketplace's directory.
        var hasMarketplaceDoctors = false

        var checked: Bool { lookups != nil || hasOverrides }
        var doctorsChecked: Bool { checked || hasMarketplaceDoctors }

        func findings(for plan: CatalogPlan) -> ResolvedFindings {
            findings[plan.key] ?? ResolvedFindings(medications: [], doctors: [])
        }
    }

    static func context(for snapshot: ReportSnapshot, lookups: LookupRun?, overrides: [OverrideValue]) -> Context {
        let planKeys = Set(snapshot.plans.map(\.key))
        let relevant = overrides.filter { planKeys.contains($0.planKey) }
        var findings: [String: ResolvedFindings] = [:]
        for plan in snapshot.plans {
            findings[plan.key] = ResolvedFindings.resolve(plan: plan, snapshot: snapshot, run: lookups, overrides: relevant)
        }
        var snapshot = snapshot
        snapshot.estimates = snapshot.plans.map { plan in
            CostEngine.estimate(
                plan: plan, enrollmentType: snapshot.enrollmentType, usage: snapshot.usage,
                medications: snapshot.medications, findings: findings[plan.key]?.medications ?? [],
                includeTaxCredit: snapshot.appliesTaxCredit
            )
        }
        let hasMarketplaceDoctors = snapshot.plans.contains { plan in
            snapshot.doctors.contains { snapshot.marketplaceStatus(of: $0, on: plan) != nil }
        }
        return Context(snapshot: snapshot, lookups: lookups, findings: findings, hasOverrides: !relevant.isEmpty,
                       hasMarketplaceDoctors: hasMarketplaceDoctors)
    }

    static func markdown(
        for snapshot: ReportSnapshot,
        lookups: LookupRun? = nil,
        overrides: [OverrideValue] = [],
        narrative: ReportNarrative? = nil
    ) -> String {
        var parts = sections(for: snapshot, lookups: lookups, overrides: overrides)
        if let narrative {
            let basis = writerInput(for: snapshot, lookups: lookups, overrides: overrides).markdown
            let section = narrativeSection(narrative, isStale: ReportWriter.hash(basis) != narrative.basisHash)
            parts.insert(section, at: min(3, parts.count)) // after title, details line and caveat
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// What the summary writer sees: the report without its summary, with family names replaced
    /// by labels. `aliases` maps labels back to names.
    static func writerInput(for snapshot: ReportSnapshot, lookups: LookupRun?, overrides: [OverrideValue]) -> (markdown: String, aliases: [String: String]) {
        let (anonymous, aliases) = snapshot.anonymized()
        return (sections(for: anonymous, lookups: lookups, overrides: overrides).joined(separator: "\n\n") + "\n", aliases)
    }

    static func narrativeSection(_ narrative: ReportNarrative, isStale: Bool) -> String {
        var lines = ["## Our take"]
        var note = "_Written by AI (\(narrative.provider)) on \(narrative.createdAt.formatted(date: .abbreviated, time: .shortened)), "
            + "using only this report's facts. The tables below are the source; check anything important there._"
        if isStale {
            note = "> **Out of date:** the report changed after this summary was written. Use **Rewrite Summary** to update it.\n\n" + note
        }
        lines.append(note)
        lines.append(narrative.text)
        if !narrative.uncheckedAmounts.isEmpty {
            lines.append("> **Check these numbers:** \(narrative.uncheckedAmounts.joined(separator: ", ")) "
                + "\(narrative.uncheckedAmounts.count == 1 ? "doesn't" : "don't") appear in the report itself. "
                + "The AI may have worked them out or gotten them wrong.")
        }
        return lines.joined(separator: "\n\n")
    }

    private static func sections(for snapshot: ReportSnapshot, lookups: LookupRun?, overrides: [OverrideValue]) -> [String] {
        let context = context(for: snapshot, lookups: lookups, overrides: overrides)
        let snapshot = context.snapshot
        var out: [String] = []

        out.append("# \(snapshot.title)")
        let location = snapshot.countyName.isEmpty
            ? "ZIP \(snapshot.zipCode)"
            : "ZIP \(snapshot.zipCode) (\(snapshot.countyName) County, \(snapshot.stateCode))"
        out.append("**Plan year \(snapshot.planYear)** · \(location) · \(snapshot.coverageDescription) · "
            + "Created \(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))"
            + (snapshot.inputsUpdatedAt.map { " · Family details updated \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
        out.append(caveat(context))

        guard !snapshot.plans.isEmpty else {
            out.append("_No plans selected._")
            return out
        }

        out.append(bottomLine(snapshot))
        out.append("## At a glance")
        out.append(glanceTable(context))
        out.append("## Medications")
        out.append(medications(context))
        out.append("## Doctors")
        out.append(doctors(context))
        out.append("## Key benefits (in-network)")
        out.append(benefitsTable(snapshot))
        out.append("## Expected-use costs by service")
        out.append(serviceTable(snapshot))
        out.append(assumptions(snapshot))
        if let lookups = context.lookups {
            out.append("## About the AI lookups")
            out.append(lookupDetails(lookups, snapshot: snapshot))
        }
        out.append("## Notes and sources")
        out.append(sources(snapshot))
        return out
    }

    // MARK: - Sections

    static func caveat(_ context: Context) -> String {
        let market = context.snapshot.resolvedMarket
        if market == .virginia { return marketplaceCaveat(context) }
        guard let lookups = context.lookups else {
            return """
            > **About these numbers.** Premiums are exact (\(market.dataSource) data). Other costs are estimates from your usage \
            assumptions. **Drug coverage and doctor networks are not checked yet**: use **Run AI Lookups**, or check \
            the links below. Before you decide, confirm details in each plan's official \(market.planDocument).
            """
        }
        return """
        > **About these numbers.** Premiums are exact (\(market.dataSource) data). Other costs are estimates. Drug coverage and \
        doctor networks were checked by AI (\(lookups.provider), \(lookups.startedAt.formatted(date: .abbreviated, time: .shortened))). \
        Each finding says how sure it is: **verified** means an official plan document says so and the app checked \
        the quote; **likely** means indirect evidence; **unknown** means not found. Answers you set yourself say \
        **you confirmed**. Before you decide, confirm details in each plan's official \(market.planDocument).
        """
    }

    static func marketplaceCaveat(_ context: Context) -> String {
        let snapshot = context.snapshot
        var text = "> **About these numbers.** Premiums come from Virginia's Insurance Marketplace for your household. "
        if snapshot.isCrossProgram {
            text += "Your current FEHB plan is shown for comparison, with your share of its premium (OPM data). "
        }
        if snapshot.appliesTaxCredit {
            text += "Savings (the premium tax credit) are the marketplace's estimate from the income you entered; the final "
                + "amount is settled when you file taxes. "
        } else {
            text += "Marketplace premiums are **full price**: the premium tax credit is not applied, because people who are "
                + "offered affordable job-based coverage such as FEHB generally can't get it. "
        }
        text += "Other costs are estimates from your usage assumptions. "
        if context.hasMarketplaceDoctors {
            text += "Doctor network status marked **marketplace** comes from the marketplace's provider directory. "
        }
        if let lookups = context.lookups {
            text += "Drug coverage\(context.hasMarketplaceDoctors ? " and other doctors" : " and doctor networks") were checked by AI "
                + "(\(lookups.provider), \(lookups.startedAt.formatted(date: .abbreviated, time: .shortened))). Each finding says how "
                + "sure it is: **verified** means an official plan document says so and the app checked the quote; **likely** "
                + "means indirect evidence; **unknown** means not found. Answers you set yourself say **you confirmed**. "
        } else {
            text += "**Drug coverage is not checked yet**: use **Run AI Lookups**, or check the links below. "
        }
        return text + "Before you decide, confirm details in each plan's official summary of benefits and coverage."
    }

    static func bottomLine(_ snapshot: ReportSnapshot) -> String {
        let rows = snapshot.plans.compactMap { plan -> (plan: CatalogPlan, estimate: PlanCostEstimate)? in
            snapshot.estimate(for: plan).map { (plan, $0) }
        }
        let baseline = rows.first { $0.plan.key == snapshot.baselinePlanKey }
        var lines = ["## Bottom line"]

        func best(_ value: (PlanCostEstimate) -> Decimal?) -> (CatalogPlan, Decimal)? {
            rows.compactMap { row in value(row.estimate).map { (row.plan, $0) } }.min { $0.1 < $1.1 }
        }
        func versus(_ plan: CatalogPlan, _ amount: Decimal, _ value: (PlanCostEstimate) -> Decimal?) -> String {
            guard let baseline, plan.key != baseline.plan.key, let base = value(baseline.estimate) else {
                return plan.key == snapshot.baselinePlanKey ? " (your current plan)" : ""
            }
            let difference = base - amount
            return difference > 0 ? ", **\(money(difference)) less** than your current plan"
                : difference < 0 ? ", \(money(-difference)) more than your current plan" : ", same as your current plan"
        }

        if let (plan, amount) = best({ $0.total(.expected) }) {
            lines.append("- **Lowest expected cost:** \(plan.displayName): \(money(amount)) a year\(versus(plan, amount) { $0.total(.expected) }).")
        }
        if let (plan, amount) = best({ $0.worstCase }) {
            lines.append("- **Lowest worst case:** \(plan.displayName): \(money(amount))\(versus(plan, amount) { $0.worstCase }).")
        }
        if let (plan, amount) = best({ $0.annualPremium }) {
            lines.append("- **Lowest premium:** \(plan.displayName): \(money(amount)) a year\(versus(plan, amount) { $0.annualPremium }).")
        }
        let unpriced = Set(rows.flatMap(\.estimate.unpricedDrugs))
        if !unpriced.isEmpty {
            lines.append("- **Not in the totals:** drug costs that couldn't be estimated (\(unpriced.sorted().joined(separator: ", "))). See Medications.")
        }
        return lines.joined(separator: "\n")
    }

    static func glanceTable(_ context: Context) -> String {
        let snapshot = context.snapshot
        let estimates = snapshot.plans.map { snapshot.estimate(for: $0) }
        let baselineEstimate = snapshot.plans.firstIndex { $0.key == snapshot.baselinePlanKey }.flatMap { estimates[$0] }

        var rows: [[String]] = []
        rows.append(["Type"] + snapshot.plans.map(\.kindDescription))
        if snapshot.resolvedMarket == .virginia {
            rows.append(["Full premium, monthly"] + snapshot.plans.map { $0.marketplace.map { money($0.monthlyPremiumBeforeSavings) } ?? "—" })
            rows.append(["Savings, monthly"] + snapshot.plans.map { plan in
                guard let quote = plan.marketplace else { return "—" }
                return snapshot.appliesTaxCredit ? "−\(money(quote.monthlySavings))" : "Not applied"
            })
        }
        if snapshot.isCrossProgram {
            // Each program bills on its own schedule, so each cell says which.
            rows.append(["Your premium, per payment"] + snapshot.plans.map { plan in
                snapshot.terms(for: plan).premiumPerPeriod.map { "\(money($0)) \(plan.market.premiumPeriod)" } ?? "—"
            })
        } else {
            rows.append(["Your premium, \(snapshot.resolvedMarket.premiumPeriod)"] + snapshot.plans.map {
                snapshot.terms(for: $0).premiumPerPeriod.map(money) ?? "—"
            })
        }
        rows.append(["Your premium, year"] + estimates.map { $0?.annualPremium.map(money) ?? "—" })
        if !snapshot.medications.isEmpty {
            rows.append(["Drug costs, year"] + estimates.map { estimate in
                guard let estimate else { return "—" }
                let unknown = estimate.unpricedDrugs.count
                let known = money(estimate.knownDrugCost)
                return unknown == 0 ? known : "\(known) + \(unknown) not estimated"
            })
        }
        if context.doctorsChecked, !snapshot.doctors.isEmpty {
            rows.append(["Doctors in network"] + snapshot.plans.map { plan in
                let doctors = context.findings(for: plan).doctors
                let yes = doctors.filter { $0.inNetwork == .yes }.count
                let unknown = doctors.filter { $0.inNetwork == .unknown }.count
                return "\(yes) of \(doctors.count)" + (unknown > 0 ? " (\(unknown) unknown)" : "")
            })
        }
        rows.append(["Est. total, low use"] + estimates.map { $0?.total(.low).map(money) ?? "—" })
        rows.append(["**Est. total, expected use**"] + estimates.map { $0?.total(.expected).map { "**\(money($0))**" } ?? "—" })
        rows.append(["Worst case"] + estimates.map { $0?.worstCase.map(money) ?? "—" })
        if let base = baselineEstimate?.total(.expected) {
            rows.append(["vs. current plan, expected"] + zip(snapshot.plans, estimates).map { plan, estimate in
                guard plan.key != snapshot.baselinePlanKey, let total = estimate?.total(.expected) else { return "—" }
                return signedMoney(total - base)
            })
        }
        return table(header: [""] + snapshot.plans.map { planHeader($0, snapshot) }, rows: rows)
    }

    static func medications(_ context: Context) -> String {
        let snapshot = context.snapshot
        guard !snapshot.medications.isEmpty else { return "_No medications listed._" }
        let plans = snapshot.plans
        var lines: [String] = []

        if !context.checked {
            lines.append("Coverage for each medication is **not checked yet**. Use **Run AI Lookups**, or check each plan's drug list:")
            lines.append("")
            lines.append(table(
                header: ["Medication", "Taken by"],
                rows: snapshot.medications.map { [$0.name + ($0.dosage.isEmpty ? "" : " (\($0.dosage))"), people($0.takenBy)] }
            ))
            lines.append("")
            lines.append(links(snapshot) { $0.formularyURL } label: { "Drug list" })
            return lines.joined(separator: "\n")
        }

        lines.append("### Coverage")
        lines.append(table(
            header: ["Medication"] + plans.map { planHeader($0, snapshot) },
            rows: snapshot.medications.enumerated().map { index, entry in
                ["**\(entry.name)**<br>\(people(entry.takenBy))"] + plans.map { plan in
                    medicationCell(context.findings(for: plan).medications[index])
                }
            }
        ))
        lines.append("")
        lines.append("### Estimated drug costs")
        lines.append(table(
            header: ["Medication (fills/year)"] + plans.map { planHeader($0, snapshot) },
            rows: snapshot.medications.map { entry in
                ["\(entry.name) (\(entry.fillsPerYear ?? 12))"] + plans.map { plan in
                    guard let line = snapshot.estimate(for: plan)?.drugLines?.first(where: { $0.medication == entry.name }) else { return "—" }
                    return line.memberPaysPerYear.map { "**\(money($0))**<br>\(line.basis)" } ?? "—<br>\(line.basis)"
                }
            }
        ))
        if snapshot.medications.contains(where: { $0.pricePerFill == nil }) {
            lines.append("")
            lines.append("_For drugs with coinsurance, add a price per fill in Settings → Medications to include them in the totals._")
        }
        lines.append("")
        lines.append("### Medication details and sources")
        for plan in plans {
            lines.append("")
            lines.append("**\(plan.displayName)**")
            for finding in context.findings(for: plan).medications {
                lines.append("- " + findingDetail(
                    name: finding.medication, notes: [finding.costNote, finding.notes.nonEmpty, finding.alternatives.map { "Alternatives: \($0)" }],
                    sourceURL: finding.sourceURL, quote: finding.sourceQuote, validationNote: finding.validationNote,
                    userConfirmed: finding.userConfirmed == true, userNote: finding.userNote
                ))
            }
            if let url = plan.formularyURL.webURL { lines.append("- [Plan drug list](\(url.absoluteString))") }
        }
        return lines.joined(separator: "\n")
    }

    static func doctors(_ context: Context) -> String {
        let snapshot = context.snapshot
        guard !snapshot.doctors.isEmpty else {
            return "_No doctors listed yet. Add them in Settings → Doctors._\n\n"
                + links(snapshot) { $0.providerDirectoryURL } label: { "Provider directory" }
        }
        let plans = snapshot.plans
        if !context.doctorsChecked {
            return [
                "Network status for each doctor is **not checked yet**. Use **Run AI Lookups**, or check each plan's provider directory:",
                "",
                table(header: ["Doctor", "Type", "Sees"], rows: snapshot.doctors.map { [$0.name, $0.specialty, people($0.patients)] }),
                "",
                links(snapshot) { $0.providerDirectoryURL } label: { "Provider directory" },
            ].joined(separator: "\n")
        }

        var lines = [table(
            header: ["Doctor"] + plans.map { planHeader($0, snapshot) },
            rows: snapshot.doctors.enumerated().map { index, entry in
                ["**\(entry.name)**<br>\(entry.specialty)"] + plans.map { plan in
                    doctorCell(context.findings(for: plan).doctors[index])
                }
            }
        )]
        lines.append("")
        lines.append("### Doctor details and sources")
        for plan in plans {
            lines.append("")
            lines.append("**\(plan.displayName)**")
            for finding in context.findings(for: plan).doctors {
                lines.append("- " + findingDetail(
                    name: finding.doctor, notes: [finding.details.nonEmpty],
                    sourceURL: finding.sourceURL, quote: finding.sourceQuote, validationNote: finding.validationNote,
                    userConfirmed: finding.userConfirmed == true, userNote: finding.userNote,
                    sharedFrom: finding.sharedFrom, sharingPhrase: plan.market.networkSharingPhrase
                ))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func benefitsTable(_ snapshot: ReportSnapshot) -> String {
        let terms = snapshot.plans.map(snapshot.terms(for:))
        var rows: [[String]] = [
            ["Deductible"] + terms.map { $0.deductible ?? "—" },
            ["Out-of-pocket max"] + terms.map { $0.outOfPocketMax ?? "—" },
            ["Rx out-of-pocket max"] + terms.map { $0.prescriptionOutOfPocketMax ?? "—" },
        ]
        if terms.contains(where: { $0.prescriptionDeductible != nil }) {
            rows.insert(["Rx deductible"] + terms.map { $0.prescriptionDeductible ?? "—" }, at: 1)
        }
        if snapshot.plans.contains(where: { $0.market == .fehb }) {
            rows.append(["Health account"] + snapshot.plans.map { plan in
                guard plan.market == .fehb else { return "—" }
                guard let estimate = snapshot.estimate(for: plan), let accountType = estimate.accountType else { return "None" }
                return "\(accountType): \(money(estimate.accountContribution))"
            })
        }
        if snapshot.plans.contains(where: { $0.market == .virginia }) {
            rows.append(["HSA-eligible"] + snapshot.plans.map { plan in
                plan.marketplace.map { $0.hsaEligible ? "Yes" : "No" } ?? "—"
            })
        }
        rows += [
            ["Primary care"] + terms.map { $0.costShare[.primaryCare] ?? "—" },
            ["Specialist"] + terms.map { $0.costShare[.specialist] ?? "—" },
            ["Mental health visit"] + terms.map { $0.costShare[.mentalHealth] ?? "—" },
            ["Urgent care"] + terms.map { $0.costShare[.urgentCare] ?? "—" },
            ["Emergency room"] + terms.map { $0.costShare[.emergency] ?? "—" },
        ]
        for tier in 0...5 {
            let values = terms.map { plan in plan.drugTiers.first { $0.tier == tier }?.description ?? "—" }
            if values.contains(where: { $0 != "—" }) { rows.append(["Drug tier \(tier)"] + values) }
        }
        return table(header: [""] + snapshot.plans.map { planHeader($0, snapshot) }, rows: rows)
    }

    static func serviceTable(_ snapshot: ReportSnapshot) -> String {
        let estimates = snapshot.plans.map { snapshot.estimate(for: $0) }
        var rows: [[String]] = CareService.allCases.map { service in
            let visits = snapshot.usage[service].expectedVisits
            return ["\(service.displayName) (\(visits))"] + estimates.map { estimate in
                estimate?.scenarios[.expected]?.lines.first { $0.service == service }.map { money($0.memberPays) } ?? "—"
            }
        }
        if !snapshot.medications.isEmpty {
            rows.append(["Prescription drugs (estimated)"] + estimates.map { $0.map { money($0.knownDrugCost) } ?? "—" })
        }
        rows.append(["**Out-of-pocket (capped)**"] + estimates.map { estimate in
            guard let scenario = estimate?.scenarios[.expected] else { return "—" }
            return "**\(money(scenario.outOfPocket))**" + (scenario.reachedOutOfPocketMax ? " (max reached)" : "")
        })
        rows.append(["Health account credit"] + estimates.map { estimate in
            guard let estimate, estimate.accountContribution > 0 else { return "—" }
            return "−\(money(estimate.accountContribution))"
        })
        return table(header: [""] + snapshot.plans.map { planHeader($0, snapshot) }, rows: rows)
    }

    static func assumptions(_ snapshot: ReportSnapshot) -> String {
        let rows = CareService.allCases.map { service in
            let assumption = snapshot.usage[service]
            return [service.displayName, "\(assumption.lowVisits)", "\(assumption.expectedVisits)", money(assumption.allowedCost)]
        }
        return """
        ### How the estimates work

        Visits are for the whole household for the year. The cost per visit is what the plan pays a provider \
        (the "allowed amount"). It only matters for coinsurance and deductibles.

        \(table(header: ["Service", "Low use", "Expected use", "Cost per visit"], rows: rows))

        - **Copays:** you pay the copay. The deductible does not apply.
        - **Coinsurance:** you pay the full visit cost until the deductible is met, then the percentage.
        - **Drugs:** the plan's stated cost per fill when the lookup found one; otherwise the copay or coinsurance \
        of the drug's tier. Coinsurance needs a price per fill. Drug deductibles and per-fill caps are not modeled. \
        Drugs count the same in low and expected use.
        - **Out-of-pocket maximum:** caps what you pay for covered in-network care. Where a plan has a separate \
        prescription maximum, drugs are capped by that instead.
        - **Health accounts:** an HSA deposit counts as money back. An HRA can only pay medical costs, so it offsets at most what you spent.
        - **Worst case** = premium + out-of-pocket maximum (+ the separate prescription maximum, if there is one) − HSA deposit.
        - Preventive care is free on every plan and is left out.
        """
        .replacingOccurrences(
            of: copayRule,
            with: snapshot.resolvedMarket == .virginia ? copayRule + "\n" + marketplaceCopayRule : copayRule
        )
    }

    private static let copayRule = "- **Copays:** you pay the copay. The deductible does not apply."
    private static let marketplaceCopayRule = "- **Copays after deductible:** you pay the full visit cost until the deductible "
        + "is met, then the copay. Where a plan's first visits are free, every visit is counted at the later cost."

    static func lookupDetails(_ lookups: LookupRun, snapshot: ReportSnapshot) -> String {
        var lines = [
            "- **Model:** \(lookups.provider)",
            "- **When:** \(lookups.startedAt.formatted(date: .abbreviated, time: .shortened))"
                + (lookups.updatedAt.map { ", updated \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
                + (lookups.finishedAt == nil ? " (did not finish)" : ""),
            "- **Tokens:** \(lookups.usage.inputTokens.formatted()) in"
                + (lookups.usage.cachedInputTokens.map { " (\($0.formatted()) from cache)" } ?? "")
                + ", \(lookups.usage.outputTokens.formatted()) out",
        ]
        if let cost = lookups.usage.cost {
            lines.append("- **Cost:** \(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))) (as charged by the provider)")
        }
        for plan in snapshot.plans {
            guard let result = lookups.result(for: plan.key) else {
                lines.append("- **\(plan.displayName):** not checked")
                continue
            }
            var line = "- **\(plan.displayName):** \(result.turns) steps"
            if let error = result.error { line += ". Stopped early: \(error)" }
            lines.append(line)
        }
        for problem in lookups.problems { lines.append("- Search tool problem: \(problem)") }
        return lines.joined(separator: "\n")
    }

    static func sources(_ snapshot: ReportSnapshot) -> String {
        var lines = ["- \(snapshot.dataCitation)"]
        for plan in snapshot.plans {
            var parts = plan.sourceDetails(for: snapshot.enrollmentType)
            if let url = plan.sbcURL.webURL { parts.append("[summary of benefits](\(url.absoluteString))") }
            if plan.marketplace != nil, let url = plan.carrierURL.webURL { parts.append("[plan brochure](\(url.absoluteString))") }
            lines.append("- **\(plan.displayName):** " + parts.joined(separator: ", "))
        }
        for estimate in snapshot.estimates {
            guard let plan = snapshot.plans.first(where: { $0.key == estimate.planKey }) else { continue }
            for note in estimate.notes { lines.append("- \(plan.displayName): \(note)") }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Cells

    static func medicationCell(_ finding: MedicationFinding) -> String {
        var parts: [String] = []
        switch finding.covered {
        case .yes: parts.append("✅ Covered")
        case .no: parts.append("❌ Not covered")
        case .unknown: parts.append("❓ Unknown")
        }
        if finding.covered == .yes {
            if let tier = finding.tier ?? finding.tierNumber.map({ "Tier \($0)" }) { parts.append(tier) }
            if finding.priorAuthorization == .yes { parts.append("prior approval") }
            if finding.stepTherapy == .yes { parts.append("step therapy") }
            if finding.quantityLimit == .yes { parts.append("quantity limit") }
        }
        parts.append(confidenceLabel(finding.confidence, userConfirmed: finding.userConfirmed == true))
        return parts.joined(separator: " · ")
    }

    static func doctorCell(_ finding: DoctorFinding) -> String {
        var parts: [String] = []
        switch finding.inNetwork {
        case .yes: parts.append("✅ In network")
        case .no: parts.append("❌ Out of network")
        case .unknown: parts.append("❓ Unknown")
        }
        parts.append(finding.fromMarketplace == true && finding.userConfirmed != true
            ? "_marketplace_"
            : confidenceLabel(finding.confidence, userConfirmed: finding.userConfirmed == true))
        var cell = parts.joined(separator: " · ")
        if finding.userConfirmed == true, let source = finding.sharedFrom {
            cell += "<br>from your answer for \(source) (same network)"
        }
        if finding.userConfirmed != true, finding.inNetwork != .yes, let url = finding.checkURL?.webURL {
            cell += "<br>[Check directory](\(url.absoluteString))"
        }
        return cell
    }

    static func confidenceLabel(_ confidence: Confidence, userConfirmed: Bool) -> String {
        userConfirmed ? "**you confirmed**" : "_\(confidence.rawValue)_"
    }

    static func findingDetail(
        name: String, notes: [String?], sourceURL: String?, quote: String?,
        validationNote: String?, userConfirmed: Bool, userNote: String?, sharedFrom: String? = nil,
        sharingPhrase: String = Market.fehb.networkSharingPhrase
    ) -> String {
        var text = "**\(name)**"
        let details = notes.compactMap(\.self).filter { !$0.isEmpty }
        if !details.isEmpty { text += ": " + details.joined(separator: " ") }
        if let quote {
            text += " Quote: “\(String(quote.prefix(220)))”"
        }
        if let url = sourceURL?.webURL {
            text += " [Source](\(url.absoluteString))"
        }
        if let validationNote { text += " _(\(validationNote))_" }
        if userConfirmed {
            text += " **You confirmed this**"
            if let sharedFrom { text += " for \(sharedFrom), which uses \(sharingPhrase)" }
            text += userNote.map { ": \($0)" } ?? "."
        }
        return text
    }

    // MARK: - Helpers

    static func planHeader(_ plan: CatalogPlan, _ snapshot: ReportSnapshot) -> String {
        plan.key == snapshot.baselinePlanKey ? "\(plan.displayName) ★ current" : plan.displayName
    }

    static func links(_ snapshot: ReportSnapshot, _ url: (CatalogPlan) -> String, label: () -> String) -> String {
        snapshot.plans.map { plan in
            if let link = url(plan).webURL {
                return "- \(plan.displayName): [\(label())](\(link.absoluteString))"
            }
            return "- \(plan.displayName): no link in \(snapshot.resolvedMarket.dataSource) data"
        }.joined(separator: "\n")
    }

    static func people(_ names: [String]) -> String {
        names.isEmpty ? "—" : names.formatted(.list(type: .and, width: .narrow))
    }

    /// A GitHub-flavored Markdown table. Cell text is escaped.
    static func table(header: [String], rows: [[String]]) -> String {
        let line: ([String]) -> String = { "| " + $0.map(cell).joined(separator: " | ") + " |" }
        let divider = "|" + header.map { _ in " --- |" }.joined()
        return ([line(header), divider] + rows.map(line)).joined(separator: "\n")
    }

    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    static func money(_ value: Decimal) -> String {
        value.formatted(.currency(code: "USD").precision(.fractionLength(0)))
    }

    static func signedMoney(_ value: Decimal) -> String {
        value > 0 ? "+\(money(value))" : value < 0 ? "−\(money(-value))" : "\(money(0))"
    }
}
