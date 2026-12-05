import SwiftData
import SwiftUI

struct PlanDetailView: View {
    let plan: CatalogPlan
    @Bindable var household: Household
    let isAvailable: Bool

    private var type: EnrollmentType { household.enrollmentType }
    private var benefits: KeyBenefits { plan.benefits }

    var body: some View {
        if let quote = plan.marketplace {
            MarketplacePlanDetailView(plan: plan, quote: quote, household: household)
        } else {
            fehbForm
        }
    }

    private var fehbForm: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.carrierName).font(.headline)
                    Text(plan.optionName).font(.title3)
                    Text("\(plan.networkType) · \(plan.optionType) · Plan code \(plan.planCode)")
                        .foregroundStyle(.secondary)
                    if !isAvailable {
                        Label("Not offered in \(household.zipCode)", systemImage: "mappin.slash")
                            .foregroundStyle(.orange)
                    } else if plan.isNationwide {
                        Label("Nationwide", systemImage: "globe")
                            .foregroundStyle(.secondary)
                    }
                }
                if plan.key == household.currentPlanKey {
                    Label("Your current plan", systemImage: "star.fill").foregroundStyle(.yellow)
                } else {
                    Button("Make This My Current Plan") { household.setCurrentPlan(plan) }
                }
            }

            Section("Premium — \(type.displayName)") {
                if let rate = plan.rate(for: type) {
                    LabeledContent("You pay (biweekly)", value: rate.employeePays.map(Money.format) ?? "—")
                    LabeledContent("Government pays (biweekly)", value: rate.governmentPays.map(Money.format) ?? "—")
                    LabeledContent("You pay (year, 26 pay periods)", value: plan.annualEmployeePremium(for: type).map(Money.format) ?? "—")
                } else {
                    Text("No active-employee rate found.").foregroundStyle(.secondary)
                }
            }

            Section("In-Network Costs") {
                row("Deductible", benefits.deductible(for: type))
                row("Out-of-pocket maximum", benefits.outOfPocketMaximum(for: type))
                row("Rx out-of-pocket maximum", benefits.prescriptionOutOfPocketMaximum(for: type))
                row("Health account", benefits.accountType)
                row("Preventive care", benefits.preventiveCare)
                row("Primary care visit", benefits.primaryCareVisit)
                row("Specialist visit", benefits.specialistVisit)
                row("Mental health visit", benefits.mentalHealthVisit)
                row("Urgent care", benefits.urgentCare)
                row("Emergency care", benefits.emergencyCare)
            }

            Section("Prescription Drug Tiers") {
                ForEach(benefits.drugTiers, id: \.tier) { tier in
                    LabeledContent("Tier \(tier.tier)") {
                        Text(tier.description).multilineTextAlignment(.trailing)
                    }
                }
                row("Mail order", benefits.mailOrder)
            }

            Section("Links") {
                link("Provider directory", plan.providerDirectoryURL)
                link("Drug list (formulary)", plan.formularyURL)
                link("Summary of benefits (SBC)", plan.sbcURL)
                link("Plan website", plan.carrierURL)
                if !plan.phone.isEmpty {
                    LabeledContent("Phone", value: plan.phone)
                }
            }

            Section("Identifiers") {
                LabeledContent("Enrollment code (\(type.displayName))", value: plan.enrollmentCodes[type] ?? "—")
                LabeledContent("Brochure", value: plan.brochureNumber)
                LabeledContent("Drug list IDs", value: plan.drugListIDs)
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
