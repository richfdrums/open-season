# OpenSeason

A native macOS app for comparing health plans: FEHB (Federal Employees Health Benefits) plans during Open Season, or individual and family plans on Virginia's Insurance Marketplace during Open Enrollment.

You describe your household once: who is covered, which doctors you see and which medications you take. OpenSeason then builds comparison reports for the plans available where you live. Each report shows what each plan is likely to cost you in a light, typical and heavy year. It also shows whether your drugs are covered and your doctors are in network, and gives a plain-English summary. Every report is saved, so you can open it again later.

It was built for one family's 2026 Open Season (plan year 2027). It is not an App Store app. You bring your own AI API key.

![A comparison report with the Findings panel open](docs/screenshots/04-findings.png)

The screenshots use a fictional sample household.

## Features

- **Plan catalog.** All 2027 FEHB plan options from OPM's public use files: premiums, deductibles, out-of-pocket maximums, copays and service areas. You can filter it by state, county or ZIP code. The OPM files are bundled with the app, and you can refresh them from OPM.
- **Virginia's Insurance Marketplace.** Each report is for one program: choose FEHB or Virginia Marketplace when you create it, so you can keep reports for both. A marketplace report can compare against your current FEHB plan, for example to see what leaving federal service would cost. The tax credit is left out by default then, because people offered FEHB generally can't get it. The app gets every plan for your household from the marketplace (marketplace.virginia.gov), the same way its guest "browse plans" pages do. You get each plan's monthly premium after savings (the premium tax credit), its deductible, out-of-pocket maximum, copays and drug tiers. Match each doctor once to the marketplace's provider directory (**Settings → Doctors**). Every plan then shows whether that doctor is in its network, straight from the marketplace instead of an AI lookup.
- **Cost engine.** The cost estimates are plain arithmetic, not AI. They cover premiums (biweekly and annual), deductibles, copays, coinsurance, out-of-pocket maximums and HSA / HRA credits, for low, expected and high usage. You can change the usage assumptions in Settings.
- **AI lookups.** An agent reads each plan's drug list, brochure and provider directory, then records for each medication and doctor:
  - coverage or network status, drug tier, prior approval or step therapy, and an estimated cost
  - a source link and a confidence level: **Verified**, **Likely** or **Unknown**

  A finding is marked "Verified" only when the app fetched the cited document during the same run and the quote is in it.
- **Your own answers.** If you confirm something yourself, for example by calling a plan, record it in the Findings panel. Your answer replaces the AI's finding and is used in every later report. A doctor answer also applies to other options that use the same provider network.
- **Report summary.** An AI writes an "Our take" section using only the report's facts. The app checks every dollar amount in it against the report.
- **Ask AI.** A chat panel next to each report answers questions about it, and the conversation is saved with the report.
- **Export.** Copy a report as Markdown, export it as a Markdown file, or print it (or save it as a PDF).

## Screenshots

**Household overview.** The household, family, doctors and medications that every report uses.

![Household overview](docs/screenshots/01-overview.png)

**Plan catalog.** Every plan option available in your ZIP code, with your share of the premium and the key benefits.

![Plan catalog](docs/screenshots/02-catalog.png)

**Comparison report.** The bottom line and the cost tables, before any AI lookups.

![Comparison report](docs/screenshots/03-report.png)

**Our take.** The AI summary, written only from the report's facts.

![AI summary](docs/screenshots/05-summary.png)

**Ask AI.** Questions about the report, answered next to its drug coverage table.

![Ask AI chat](docs/screenshots/06-chat.png)

**Settings → AI.** One provider and model for each task.

<img src="docs/screenshots/07-settings-ai.png" alt="AI settings" width="500">

## Privacy

- API keys are kept in the macOS Keychain.
- AI providers never receive family names. Names are replaced with labels such as "Spouse (49)" before any request, including names you type in chat questions. The model receives only:
  - medication names
  - doctor names and specialties
  - your ZIP code
  - each person's role and age
- Virginia's Insurance Marketplace receives only what it needs to quote plans: your ZIP code, county and expected income, each person's relationship (self, spouse or child) and birth year, and the directory records of the doctors you matched. It never receives names. Birth dates are sent as July 1 of each birth year. Your income is never sent to an AI provider.
- All other data (household, reports, plan catalog) is stored on your Mac.

## AI providers

OpenSeason can use any OpenAI-compatible API, or the Anthropic Messages API directly. The default is [OpenRouter](https://openrouter.ai) with `deepseek/deepseek-v4.1-flash`, which is cheap and handles tool calls well.

You can choose a different provider and model for each task in **Settings → AI**:

| Task | What it does |
|---|---|
| Drug and doctor lookups | Runs the agent loop that reads plan documents |
| Report writing | Writes the "Our take" summary |
| Ask AI chat | Answers questions about a report |

Each provider has a **Test Connection** button. It checks a plain reply and a tool-call round trip. Each report shows what its AI calls cost, when the provider reports costs (OpenRouter does).

You can also add web search tools in **Settings → Search**, as MCP servers that run on your Mac (stdio).

## Requirements

- macOS 26 or later
- Xcode 26 (Swift 6)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- An API key for OpenRouter, or another supported provider

## Installing

```sh
brew install xcodegen
./install.sh
```

The script builds the app and copies it to `/Applications` (or `~/Applications` if `/Applications` isn't writable). To update, pull the latest changes and run it again. Your household, reports and settings are kept: they're stored in `~/Library/Application Support/OpenSeason`, not in the app.

## Building

The Xcode project is generated from `project.yml` and is not checked in.

```sh
brew install xcodegen
xcodegen generate
open OpenSeason.xcodeproj
```

To build and test from the command line:

```sh
xcodebuild -project OpenSeason.xcodeproj -scheme OpenSeason \
  -destination 'platform=macOS' -derivedDataPath build test
```

The built app is at `build/Build/Products/Debug/OpenSeason.app`.

Run `xcodegen generate` again after you add or remove source files.

## First run

1. Open **Settings → Household** and set your ZIP code, enrollment type and current plan. Then add your family, doctors and medications in the **Family**, **Doctors** and **Medications** tabs.
   - For Virginia's Insurance Marketplace, also enter your expected household income in **Settings → Household** (your ZIP code and county must be in Virginia). In **Settings → Doctors**, use **Find in the Marketplace Directory…** for each doctor. Then open **Plan Catalog**, switch it to **Virginia Marketplace**, and click **Get Plans**. Choose **Virginia Marketplace** at the top of **New Comparison…**.
2. Open **Settings → AI**, add a provider, and paste its API key into the app. The key is saved in the Keychain.
3. Open **Reports** and click **New Comparison…**. Choose the plans to compare with your current plan.
4. In the report toolbar, use the lookups menu (✨) to run the AI lookups. Then use **Write Summary**.
5. Check the findings in the **Findings** panel, and ask follow-up questions in **Ask AI**.

## Limitations

- **Provider directories.** Most are interactive search apps that the AI cannot use, so doctor lookups often return "Unknown" with a link to the directory. Check the directory yourself and record your answer in Findings. You can turn off doctor lookups in **Settings → AI**.
- **Drug lists** on some insurer sites are hard to reach or are only available as interactive cost tools. Treat "Likely" and "Unknown" drug findings as prompts to check the plan's drug list yourself.
- **Estimates.** Costs are estimates based on your usage assumptions. The plan brochure is the official statement of benefits.
- **Virginia's Insurance Marketplace:**
  - Ages are worked out from birth years and assume a birthday after January 1. Someone born on January 1 is quoted one year younger than they are.
  - Everyone in **Settings → Family** is quoted as needing coverage. Family members other than a spouse are quoted as children (dependents).
  - Savings are the marketplace's estimate from the income you enter. The final tax credit is settled when you file taxes.
  - The marketplace's own drug check marks even common generics as not covered, so the app ignores it. Drug coverage comes from AI lookups of each plan's drug list.
  - Plans and doctor network results are saved when you fetch them. If you change your household, income or doctor matches, click **Get Plans** again.

This app helps you compare plans. It is not medical, financial or benefits advice.

## Project layout

```
OpenSeason/
  AI/          LLM clients (OpenAI-compatible, Anthropic), Keychain, agent tools, MCP client
  App/         App entry point
  Catalog/     Plan catalog store, service areas
  Markets/     Market-specific plan data: FEHB (OPM file import) and Virginia (marketplace client)
  Costs/       Cost engine and usage assumptions
  Lookups/     Lookup agent, planner, runner, findings and your own answers
  Models/      SwiftData models (household, family, doctors, medications, reports)
  Reports/     Report snapshot, Markdown composer, AI summary writer, chat
  Resources/   Bundled OPM 2027 files, Markdown renderer and report CSS
  Services/    First-launch defaults
  Views/       SwiftUI views (catalog, reports, settings)
OpenSeasonTests/   Swift Testing tests
design/            App icon source
docs/PLAN.md       Design decisions and build history
docs/screenshots/  README screenshots (fictional sample household)
project.yml        XcodeGen project spec
```

## Data locations

| What | Where |
|---|---|
| Household, reports and your answers | `~/Library/Application Support/OpenSeason/OpenSeason.store` |
| Plan catalog and cached documents | `~/Library/Application Support/OpenSeason/` |
| API keys | macOS Keychain |
