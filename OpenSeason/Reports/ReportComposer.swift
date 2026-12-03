import Foundation

/// Writes the deterministic comparison report as Markdown (GitHub-flavored tables).
enum ReportComposer {
    static func markdown(for snapshot: ReportSnapshot) -> String {
        var out: [String] = []
        let plans = snapshot.plans

        out.append("# \(snapshot.title)")
        let location = snapshot.countyName.isEmpty
            ? "ZIP \(snapshot.zipCode)"
            : "ZIP \(snapshot.zipCode) (\(snapshot.countyName) County, \(snapshot.stateCode))"
        out.append("**Plan year \(snapshot.planYear)** · \(location) · \(snapshot.enrollmentType.displayName) · "
            + "Created \(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))")
        out.append("""
        > **About these numbers.** Premiums are exact (OPM data). Other costs are estimates from your usage \
        assumptions, for medical visits only. **Prescription drug costs and doctor networks are not checked yet.** \
        Before you decide, confirm details in each plan's official brochure.
        """)

        guard !plans.isEmpty else {
            out.append("_No plans selected._")
            return out.joined(separator: "\n\n")
        }

        out.append(bottomLine(snapshot))
        out.append("## At a glance")
        out.append(glanceTable(snapshot))
        out.append("## Key benefits (in-network)")
        out.append(benefitsTable(snapshot))
        out.append("## Expected-use costs by service")
        out.append(serviceTable(snapshot))
        out.append(assumptions(snapshot))
        out.append("## Medications")
        out.append(medications(snapshot))
        out.append("## Doctors")
        out.append(doctors(snapshot))
        out.append("## Notes and sources")
        out.append(sources(snapshot))
        return out.joined(separator: "\n\n") + "\n"
    }

    // MARK: - Sections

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
        return lines.joined(separator: "\n")
    }

    static func glanceTable(_ snapshot: ReportSnapshot) -> String {
        let estimates = snapshot.plans.map { snapshot.estimate(for: $0) }
        let baselineEstimate = snapshot.plans.firstIndex { $0.key == snapshot.baselinePlanKey }.flatMap { estimates[$0] }

        var rows: [[String]] = []
        rows.append(["Type"] + snapshot.plans.map { "\($0.networkType) · \($0.optionType)" })
        rows.append(["Your premium, biweekly"] + snapshot.plans.map {
            $0.rate(for: snapshot.enrollmentType)?.employeePays.map(money) ?? "—"
        })
        rows.append(["Your premium, year"] + estimates.map { $0?.annualPremium.map(money) ?? "—" })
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

    static func benefitsTable(_ snapshot: ReportSnapshot) -> String {
        let type = snapshot.enrollmentType
        let benefits = snapshot.plans.map(\.benefits)
        var rows: [[String]] = [
            ["Deductible"] + benefits.map { $0.deductible(for: type) ?? "—" },
            ["Out-of-pocket max"] + benefits.map { $0.outOfPocketMaximum(for: type) ?? "—" },
            ["Rx out-of-pocket max"] + benefits.map { $0.prescriptionOutOfPocketMaximum(for: type) ?? "—" },
            ["Health account"] + zip(snapshot.plans, benefits).map { plan, benefit in
                guard let estimate = snapshot.estimate(for: plan), let accountType = estimate.accountType else { return "None" }
                return "\(accountType): \(money(estimate.accountContribution))"
            },
            ["Primary care"] + benefits.map { $0.primaryCareVisit ?? "—" },
            ["Specialist"] + benefits.map { $0.specialistVisit ?? "—" },
            ["Mental health visit"] + benefits.map { $0.mentalHealthVisit ?? "—" },
            ["Urgent care"] + benefits.map { $0.urgentCare ?? "—" },
            ["Emergency room"] + benefits.map { $0.emergencyCare ?? "—" },
        ]
        for tier in 0...5 {
            let values = benefits.map { benefit in benefit.drugTiers.first { $0.tier == tier }?.description ?? "—" }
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
        - **Out-of-pocket maximum:** caps what you pay for covered in-network care.
        - **Health accounts:** an HSA deposit counts as money back. An HRA can only pay medical costs, so it offsets at most what you spent.
        - **Worst case** = premium + out-of-pocket maximum (+ the separate prescription maximum, if there is one) − HSA deposit.
        - Preventive care is free on every plan and is left out. Prescription drugs are not included yet.
        """
    }

    static func medications(_ snapshot: ReportSnapshot) -> String {
        guard !snapshot.medications.isEmpty else { return "_No medications listed._" }
        var lines = ["Coverage for each medication (tier, prior approval, your cost) is **not checked yet**. Check each plan's drug list:", ""]
        lines.append(table(
            header: ["Medication", "Taken by"],
            rows: snapshot.medications.map { [$0.name + ($0.dosage.isEmpty ? "" : " (\($0.dosage))"), people($0.takenBy)] }
        ))
        lines.append("")
        lines.append(links(snapshot) { $0.formularyURL } label: { "Drug list" })
        return lines.joined(separator: "\n")
    }

    static func doctors(_ snapshot: ReportSnapshot) -> String {
        guard !snapshot.doctors.isEmpty else {
            return "_No doctors listed yet. Add them in Settings → Doctors._\n\n"
                + links(snapshot) { $0.providerDirectoryURL } label: { "Provider directory" }
        }
        var lines = ["Network status for each doctor is **not checked yet**. Check each plan's provider directory:", ""]
        lines.append(table(
            header: ["Doctor", "Type", "Sees"],
            rows: snapshot.doctors.map { [$0.name, $0.specialty, people($0.patients)] }
        ))
        lines.append("")
        lines.append(links(snapshot) { $0.providerDirectoryURL } label: { "Provider directory" })
        return lines.joined(separator: "\n")
    }

    static func sources(_ snapshot: ReportSnapshot) -> String {
        var lines = ["- \(snapshot.dataCitation)"]
        for plan in snapshot.plans {
            var parts = ["Brochure \(plan.brochureNumber)", "enrollment code \(plan.enrollmentCodes[snapshot.enrollmentType] ?? "—")"]
            if let url = plan.sbcURL.webURL { parts.append("[summary of benefits](\(url.absoluteString))") }
            lines.append("- **\(plan.displayName):** " + parts.joined(separator: ", "))
        }
        for estimate in snapshot.estimates {
            guard let plan = snapshot.plans.first(where: { $0.key == estimate.planKey }) else { continue }
            for note in estimate.notes { lines.append("- \(plan.displayName): \(note)") }
        }
        return lines.joined(separator: "\n")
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
            return "- \(plan.displayName): no link in OPM data"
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
