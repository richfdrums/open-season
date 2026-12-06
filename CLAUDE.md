# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

OpenSeason is a native macOS SwiftUI app that compares health plans for one household: FEHB plans during Open Season, or Virginia's Insurance Marketplace (ACA) plans during Open Enrollment. Read `README.md` for features and `docs/PLAN.md` for design decisions and build history.

## Commands

`xcode-select` may point at the Command Line Tools, so set `DEVELOPER_DIR` for `xcodebuild`. The `.xcodeproj` is generated and git-ignored. Run `xcodegen generate` after you add, remove or rename source files.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate

# All tests (Swift Testing). Use build-alt so you don't touch the app the user is running from build/.
xcodebuild -project OpenSeason.xcodeproj -scheme OpenSeason -destination 'platform=macOS' -derivedDataPath build-alt test

# One suite, or one test (note the trailing "()")
xcodebuild ... test -only-testing:OpenSeasonTests/ReportChatTests
xcodebuild ... test -only-testing:'OpenSeasonTests/ReportChatTests/anonymizesNamesTypedInQuestions()'

# Build the app the user runs (build/Build/Products/Debug/OpenSeason.app)
xcodebuild -project OpenSeason.xcodeproj -scheme OpenSeason -destination 'platform=macOS' -derivedDataPath build build
```

- There is no linter.
- `LiveProviderTests` make real network calls and are off by default. To enable them, pass `TEST_RUNNER_OPENSEASON_LIVE=1`. The paid lookup test also needs `TEST_RUNNER_OPENROUTER_API_KEY`. Never commit a key.
- Don't launch or relaunch the app yourself. The user may be running lookups in it. After you rebuild into `build/`, tell them to quit and reopen it.
- SourceKit errors such as "cannot find type" or "No such module 'Testing'" are often stale indexing. Trust the `xcodebuild` result.

## Architecture

Swift 6 with complete strict concurrency, macOS 26+, and SwiftData. The only package dependency is ZIPFoundation, which reads the OPM `.xlsx` files.

### Markets

A `Market` (`Markets/Market.swift`) is an insurance program a report compares plans from: `.fehb` or `.virginia` (Virginia's Insurance Marketplace). A market supplies the plan data, the premium period and the wording that AI prompts and the report use ("OPM" / "Virginia marketplace", "brochure" / "summary of benefits", "biweekly" / "monthly").
- Shared code reads a plan's prices and benefits through `PlanTerms` (`Markets/PlanTerms.swift`), never through a market's own format. `CatalogPlan.terms(for:)` (`Markets/CatalogPlan+Market.swift`) dispatches: FEHB builds terms from OPM columns (`Markets/FEHB/FEHB.swift`), Virginia from the plan's `marketplace` quote (`Markets/Virginia/MarketplacePlan.swift`).
- OPM-specific code (the import, `KeyBenefits`, enrollment types and rates) lives in `Markets/FEHB/`.
- The program is chosen **per report**, not per household. `ReportSnapshot.market` is the report's program (nil in old reports means FEHB). `Household.market` only remembers which program the Plan Catalog and New Report last showed.
- The household keeps a current plan per program: `currentPlanKey` (FEHB) and `marketplaceCurrentPlanKey`; `setCurrentPlan` picks the field from `plan.market`.
- A marketplace report may use the current FEHB plan as its baseline (`snapshot.isCrossProgram`). Then rows that depend on the program say so per plan (premium per payment, "Health account" vs. "HSA-eligible"), and each plan's lookups use its own program (`LookupJob.market = plan.market`).
- `ReportSnapshot.includesTaxCredit` (nil means yes) prices marketplace plans with or without the premium tax credit. Always get a report's plan terms through `snapshot.terms(for:)`, and pass `includeTaxCredit: snapshot.appliesTaxCredit` to `CostEngine.estimate(plan:…)`.
- **FEHB output must not change when you work on another market.** Put market-specific report rows and wording behind `snapshot.resolvedMarket`/`plan.marketplace` checks.

#### Virginia's Insurance Marketplace (`Markets/Virginia/`)

- `VirginiaMarketplaceClient` runs the site's guest shopping flow on one cookie session (CSRF token → `calculateSavings` → shopping ID → save preferences with the matched doctors → `getIndividualPlans`). It also looks up counties for a ZIP code and searches the provider directory. `tools/vim-api.sh` makes the same calls from the shell. When you (Claude) need to call the marketplace, use only that script; ad-hoc scripted calls are blocked.
- A Virginia plan is a `CatalogPlan` with `marketplace: MarketplaceQuote` set: household-specific monthly premiums before and after savings, deductibles and limits, and each matched doctor's network status. Keys are `"va|<plan ID>"`, e.g. `"va|88380VA0990018-01"`. Benefit text (`"$30 Copay"`) is in `inNetwork`, keyed by the marketplace's names (`MarketplaceBenefit`).
- `CatalogStore` keeps the last quote as the Virginia catalog (`virginia-marketplace.json`). `MarketplaceRequest.fingerprint` tells the catalog view when the household changed since the fetch.
- Privacy: `MarketplaceRequest` sends no names; birth dates are July 1 of each birth year. Household income (`Household.annualIncome`) goes only to the marketplace, never into a report or prompt.
- A doctor matched in Settings (`Doctor.marketplaceProviderID` / `marketplaceProviderData`) gets its network status from the marketplace (`DoctorFinding.fromMarketplace`). That answer beats an AI finding, the family's own answer beats both, and `LookupPlanner` skips those doctors. The marketplace's own drug check is unreliable, so drugs always use AI lookups.
- Tests use trimmed real replies in `OpenSeasonTests/Fixtures/` (fictional household, made-up doctor). `LiveMarketplaceTests` calls the real site and is off by default.

### Data flow of a report

1. **Catalog** (`Catalog/`, OPM import in `Markets/FEHB/`): the bundled OPM 2027 public use files (`Resources/OPM/2027`) are parsed into a `PlanCatalog`, which is cached as JSON in Application Support. A Virginia household's catalog is its last marketplace quote instead (see Markets). `CatalogStore.catalog(for: market)` returns the right one. Each `CatalogPlan` has:
   - `key`: the plan code plus the option name, e.g. `"11|basic option"` (Virginia: `"va|<plan ID>"`). Overrides and lookups use this key.
   - the plan's service area, benefits and rates
   - its brochure, formulary and provider directory URLs
   - `networkGroup`: the brochure plus a hash of the service area (Virginia: carrier plus network name). Options with the same group share a provider network.
2. **Snapshot** (`Reports/ReportSnapshot.swift`): when a report is created, the household, people, doctors, medications, usage assumptions and chosen plans are frozen into a `ReportSnapshot` and stored on `ComparisonReport`. Reports never read live settings. "Update from Settings" makes a new snapshot.
3. **Costs** (`Costs/`): deterministic arithmetic with no AI. `CostEngine.estimate(planKey:terms:…)` computes premiums and out-of-pocket costs for each usage scenario from a plan's `PlanTerms`. `CostShare` parses both OPM wording ("$35 Copayment") and the marketplace's ("$50 Copay after deductible", "No Charge after deductible").
4. **Lookups** (`Lookups/`):
   - `LookupPlanner` finds the work still pending (one job per plan, for its medications and doctors). This allows incremental "Look Up Missing Items" runs.
   - `LookupRunner` (`@MainActor`) runs `LookupAgent`: a tool-calling loop over `ToolBox` (`fetch_url`, `search_document`, MCP tools, `record_*_finding`). Its results are merged into `LookupRun`.
   - A finding is downgraded from "verified" to "likely" unless its quote is in a document that was fetched in the same run.
5. **Overrides** (`Lookups/FindingOverride.swift`): answers the user sets in the Findings panel. They are stored separately from reports, so they apply to every report. `ResolvedFindings.resolve` merges the AI findings with the overrides:
   - An exact plan match wins.
   - Otherwise a doctor answer from another plan with the same `networkGroup` applies (`sharedFrom`).
   - Drug answers are never shared between plans.
6. **Markdown** (`Reports/ReportComposer.swift`): builds the report Markdown from the snapshot, lookups and overrides. `MarkdownWebView` renders it in WKWebView with the bundled `marked` + DOMPurify + `report.css`.
7. **AI summary and chat** (`Reports/ReportWriter.swift`, `Reports/ReportChat.swift`, `Views/Reports/ChatPanel.swift`): the model gets only the report text. Both have no tools.
   - `ReportWriter` checks the dollar amounts in its summary against the report. A summary is marked out of date when the hash of the report text changes.
   - Chat streams through `LLMClient.stream`.

### Privacy invariant: family names never reach a model

`ReportSnapshot.anonymized()` replaces each family name with a label such as "Spouse (49)" and returns the `aliases` (label → name). Use it for every AI request.
- `ReportChat.anonymize` also replaces names that the user types in a question.
- `ReportWriter.restoreNames` puts names back for display only.
- Stored chat messages and the lookup inputs keep the labels.
- Tests check that names don't leak. Keep that coverage when you add a new AI path.

### AI layer (`AI/`)

- `LLMClient` is provider-neutral. It has two adapters: `OpenAICompatibleClient` (OpenRouter, the default) and `AnthropicClient` (raw HTTP, Messages API). `LLMClientFactory` builds one from a `ProviderConfig`.
- `AIProviderProfile` (SwiftData) stores the provider settings. Its API key is in the Keychain (`Keychain.swift`).
- `AITask` (`.lookups`, `.reportWriting`, `.chat`) chooses which profile is used for each task.
- `HTTPTransport` retries HTTP 408, 429 and 5xx responses, and transient `URLError`s.
- The default model is OpenRouter `deepseek/deepseek-v4.1-flash`. Don't add Ollama or OpenCode providers. They were removed on purpose.

### Persistence

- `AppStore` builds the SwiftData container: `~/Library/Application Support/OpenSeason/OpenSeason.store`. Tests get an in-memory store.
- Store large blobs (snapshot, lookup run, chat) as `@Attribute(.externalStorage) Data` with Codable get/set wrappers on `ComparisonReport`.
- New model properties need default values, so that existing stores migrate without a schema migration plan.
- `DefaultDataSeeder` seeds the default household in numbered versions (`currentVersion`). To add a default, add a new version step. Don't edit an old step, because each step runs only once per store.

### Test helpers

- `MockURLProtocol` and `uniqueHost()` (`OpenSeasonTests/AIClientTests.swift`): queue HTTP replies (including failures) for each host. Give each test its own host.
- `ScriptedClient` (`LookupAgentTests.swift`): an `LLMClient` that returns scripted turns, for agent-loop tests.
- `ReportWriterTests().snapshot()` and `makePlan(...)` (`CostAndReportTests.swift`): build fixtures. `makePlan` gives each plan its own brochure by default, so plans don't share a network by accident.

## Gotchas

- In SwiftUI `List`/`ForEach`, IDs must be unique across the whole list, not only within one section. Repeated IDs made one plan's Findings rows show under another plan. Make the ID include the plan key.
- Toolbar `Menu` items don't update their `.disabled` state reliably. Leave them enabled, and report "nothing to do" when the action runs.

## Conventions

- Use Conventional Commits. Branch prefixes are `feat/`, `fix/` and `doc/`.
- Update `docs/PLAN.md` when you finish a build step or make a design decision.
