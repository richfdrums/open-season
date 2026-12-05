import SwiftUI

/// Details of one Virginia marketplace plan, as quoted for the household.
struct MarketplacePlanDetailView: View {
    let plan: CatalogPlan
    let quote: MarketplaceQuote
    @Bindable var household: Household

    private var terms: PlanTerms { plan.terms(for: household.enrollmentType) }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.carrierName).font(.headline)
                    Text(plan.optionName).font(.title3)
                    Text("\(plan.kindDescription) · Plan ID \(quote.planID)")
                        .foregroundStyle(.secondary)
                    if let rating = quote.qualityRating, let stars = Int(rating) {
                        Text("Quality rating: " + String(repeating: "★", count: stars) + String(repeating: "☆", count: max(0, 5 - stars)))
                            .foregroundStyle(.secondary)
                            .help("The marketplace's overall quality rating, out of 5")
                    }
                }
                if plan.key == household.marketplaceCurrentPlanKey {
                    Label("Your current plan", systemImage: "star.fill").foregroundStyle(.yellow)
                } else {
                    Button("Make This My Current Marketplace Plan") { household.setCurrentPlan(plan) }
                }
            }

            Section("Premium — monthly") {
                LabeledContent("Full premium", value: Money.format(quote.monthlyPremiumBeforeSavings))
                LabeledContent("Savings (estimated)", value: "−" + Money.format(quote.monthlySavings))
                LabeledContent("You pay", value: Money.format(quote.monthlyPremium))
                LabeledContent("You pay (year)", value: Money.format(quote.monthlyPremium * 12))
                if quote.members.count > 1 {
                    ForEach(Array(quote.members.enumerated()), id: \.offset) { _, member in
                        LabeledContent("Age \(member.age), before savings", value: Money.format(member.monthlyPremium))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("In-Network Costs") {
                row("Deductible", quote.deductible)
                row("Drug deductible", quote.drugDeductible)
                row("Out-of-pocket maximum", quote.outOfPocketMax)
                row("Drug out-of-pocket maximum", quote.drugOutOfPocketMax)
                LabeledContent("HSA-eligible", value: quote.hsaEligible ? "Yes" : "No")
                ForEach(MarketplaceBenefit.highlights, id: \.key) { item in
                    row(item.name, plan.inNetwork[item.key])
                }
            }

            Section("Prescription Drug Tiers") {
                ForEach(terms.drugTiers, id: \.tier) { tier in
                    LabeledContent("Tier \(tier.tier)") {
                        Text(tier.description).multilineTextAlignment(.trailing)
                    }
                }
            }

            if !quote.providers.isEmpty {
                Section {
                    ForEach(quote.providers, id: \.providerID) { provider in
                        HStack(alignment: .top) {
                            Image(systemName: provider.status == .yes ? "checkmark.circle.fill" : provider.status == .no ? "xmark.circle.fill" : "questionmark.circle")
                                .foregroundStyle(provider.status == .yes ? .green : provider.status == .no ? .red : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name)
                                Text(provider.status == .yes ? "In network" : provider.status == .no ? "Out of network" : "No network status")
                                    .font(.caption).foregroundStyle(.secondary)
                                ForEach(provider.inNetworkAddresses, id: \.self) { address in
                                    Text(address).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Your Doctors")
                } footer: {
                    Text("From the marketplace's provider directory, for the doctors you matched in Settings → Doctors.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Links") {
                link("Provider directory", plan.providerDirectoryURL)
                link("Drug list (formulary)", plan.formularyURL)
                link("Summary of benefits (SBC)", plan.sbcURL)
                link("Plan brochure", plan.carrierURL)
            }

            Section("Identifiers") {
                LabeledContent("Plan ID", value: quote.planID)
                LabeledContent("Network") {
                    Text(quote.networkName).multilineTextAlignment(.trailing)
                }
                LabeledContent("Quoted", value: quote.quotedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value {
            LabeledContent(label) {
                Text(value).multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder
    private func link(_ label: String, _ text: String) -> some View {
        if let url = text.webURL {
            Link(destination: url) {
                Label(label, systemImage: "arrow.up.right.square")
            }
        }
    }
}
