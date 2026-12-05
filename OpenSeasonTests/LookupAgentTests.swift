import AppKit
import Foundation
import Testing
@testable import OpenSeason

/// Returns scripted responses in order and records the requests it received.
final class ScriptedClient: LLMClient, @unchecked Sendable {
    private var responses: [LLMResponse]
    private(set) var requests: [LLMRequest] = []
    private let lock = NSLock()

    init(_ responses: [LLMResponse]) { self.responses = responses }

    func send(_ request: LLMRequest) async throws -> LLMResponse {
        try lock.withLock {
            requests.append(request)
            guard !responses.isEmpty else { throw LLMError.badResponse("script exhausted") }
            return responses.removeFirst()
        }
    }

    func listModels() async throws -> [LLMModelInfo] { [] }
}

extension LLMResponse {
    static func tools(_ calls: [(String, JSONValue)]) -> LLMResponse {
        LLMResponse(
            turn: LLMAssistantTurn(text: "", toolCalls: calls.enumerated().map { index, call in
                LLMToolCall(id: "call_\(index)_\(call.0)", name: call.0, arguments: call.1, rawArguments: call.1.jsonString)
            }, providerContent: nil),
            stopReason: .toolUse, usage: LLMUsage(inputTokens: 100, outputTokens: 20), model: "scripted"
        )
    }

    static func text(_ text: String) -> LLMResponse {
        LLMResponse(turn: LLMAssistantTurn(text: text, toolCalls: [], providerContent: nil),
                    stopReason: .endTurn, usage: LLMUsage(inputTokens: 50, outputTokens: 5), model: "scripted")
    }
}

func medicationArgs(_ name: String, confidence: String, url: String?, quote: String?) -> JSONValue {
    [
        "medication": .string(name), "covered": "yes", "tier": "Tier 4", "tier_number": 4,
        "prior_authorization": "yes", "step_therapy": "no", "quantity_limit": "unknown",
        "member_cost_per_fill": nil, "cost_note": "35% coinsurance", "alternatives": nil,
        "source_url": url.map { .string($0) } ?? nil, "source_quote": quote.map { .string($0) } ?? nil,
        "confidence": .string(confidence), "notes": "",
    ]
}

func lookupJob(meds: [String] = ["Skyrizi"], doctors: [String] = ["Dr. Ana Lee"]) -> LookupJob {
    LookupJob(
        plan: makePlan(key: "11|basic option", carrier: "Blue Cross", option: "Basic Option", benefits: copayBenefits),
        medications: meds.map { MedicationQuery(name: $0, dosage: "") },
        doctors: doctors.map { DoctorQuery(name: $0, specialty: "Dermatology", practice: "", location: "McLean, VA") },
        zipCode: "22102", stateCode: "VA", enrollmentType: .selfAndFamily
    )
}

let formularyHTML = """
<html><head><title>2027 Drug List</title><script>var x = "<p>hidden</p>";</script></head>
<body><h1>2027 Preferred Drug List</h1>
<table><tr><th>Drug</th><th>Tier</th></tr>
<tr><td>SKYRIZI (risankizumab-rzaa) injection</td><td>Tier 4 &ndash; Preferred specialty, PA</td></tr>
<tr><td>Methylphenidate ER</td><td>Tier 1</td></tr></table>
<a href="/docs/full-list.pdf">Full drug list (PDF)</a> <a href="javascript:void(0)">menu</a>
</body></html>
"""

// MARK: - Documents

struct DocumentToolTests {
    func store(host: String) -> DocumentStore {
        DocumentStore(session: MockURLProtocol.session())
    }

    @Test func extractsTextAndLinksFromHTML() {
        let extracted = HTMLText.extract(formularyHTML, baseURL: URL(string: "https://plan.test/rx/")!)
        #expect(extracted.title == "2027 Drug List")
        #expect(extracted.text.contains("SKYRIZI (risankizumab-rzaa) injection | Tier 4 – Preferred specialty, PA"))
        #expect(!extracted.text.contains("hidden"), "scripts are removed")
        #expect(extracted.links == [.init(text: "Full drug list (PDF)", url: "https://plan.test/docs/full-list.pdf")])
    }

    @Test func decodesEntities() {
        #expect(HTMLText.decodeEntities("A &amp; B &#8212; &#x41; &lt;x&gt;") == "A & B — A <x>")
    }

    @Test func fetchesChunksAndCaches() async throws {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 200, body: formularyHTML, headers: ["Content-Type": "text/html"])])
        let store = store(host: host)
        let tool = FetchURLTool(store: store, chunkSize: 60)
        let first = await tool.run(["url": .string("https://\(host)/rx"), "start": nil])
        #expect(!first.isError)
        #expect(first.content.contains("Title: 2027 Drug List"))
        #expect(first.content.contains("call fetch_url with start=60"))
        #expect(first.content.contains("Full drug list (PDF): https://\(host)/docs/full-list.pdf"))

        let second = await tool.run(["url": .string("https://\(host)/rx/"), "start": 60])
        #expect(!second.isError)
        #expect(!second.content.contains("Links on this page"))
        #expect(MockURLProtocol.requests(host: host).count == 1, "the second read uses the cache")
        #expect(await store.wasFetched("https://\(host)/rx#top") != nil)
    }

    @Test func ranksAndFiltersLinks() {
        let links = (0..<100).map { FetchedDocument.Link(text: "Menu item \($0)", url: "https://plan.test/menu/\($0)") }
            + [FetchedDocument.Link(text: "FEP Blue Basic drug list", url: "https://cvs.test/Traditional_FEP_Blue_Basic_FEHB_OE.pdf")]
        let document = FetchedDocument(url: URL(string: "https://plan.test/pharmacy")!, title: "Pharmacy", text: "Pharmacy page",
                                       links: links, isPDF: false, rendered: false)
        let page = FetchURLTool.render(document, start: 0, chunkSize: 1000, maxLinks: 60)
        let firstLink = page.components(separatedBy: "\n").first { $0.hasPrefix("- ") }
        #expect(firstLink == "- FEP Blue Basic drug list: https://cvs.test/Traditional_FEP_Blue_Basic_FEHB_OE.pdf")
        #expect(page.contains("41 more links not shown"))

        let filtered = FetchURLTool.render(document, start: 0, chunkSize: 1000, maxLinks: 60, linkFilter: "PDF")
        #expect(filtered.contains("Links containing “PDF” (1 of 101)"))
        #expect(!filtered.contains("Menu item"))
    }

    @Test func searchFindsPhrasesWithPages() {
        let text = "[Page 1]\nIntro text.\n\n[Page 7]\nSKYRIZI 150 MG/ML Tier 4 PA\n\n[Page 9]\nrisankizumab note"
        let snippets = SearchDocumentTool.search(text, query: "skyrizi", maxSnippets: 5, context: 20)
        #expect(snippets.count == 1)
        #expect(snippets.first?.page == 7)
        #expect(snippets.first?.text.contains("SKYRIZI 150 MG/ML") == true)
        // Falls back to the first meaningful word that appears when the phrase isn't found.
        let fallback = SearchDocumentTool.search(text, query: "the risankizumab injection", maxSnippets: 5, context: 10)
        #expect(fallback.first?.page == 9)
        #expect(SearchDocumentTool.effectiveTerm(text, query: "Skyrizi \"Basic Option\" 2027 drug list") == "Skyrizi")
        #expect(SearchDocumentTool.effectiveTerm(text, query: "skyrizi") == "skyrizi")
        #expect(SearchDocumentTool.effectiveTerm(text, query: "2027 drug list") == "2027 drug list")
        #expect(SearchDocumentTool.search(text, query: "Wegovy", maxSnippets: 5, context: 10).isEmpty)
    }

    @Test func readsPDFPages() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for line in ["Introduction page", "WEGOVY Tier 3 PA required"] {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 14)]).draw(at: CGPoint(x: 72, y: 700))
            NSGraphicsContext.current = nil
            context.endPDFPage()
        }
        context.closePDF()

        let document = try DocumentStore.pdfDocument(data as Data, url: URL(string: "https://plan.test/list.pdf")!)
        #expect(document.isPDF)
        #expect(document.text.contains("[Page 2]"))
        let snippets = SearchDocumentTool.search(document.text, query: "Wegovy", maxSnippets: 3, context: 30)
        #expect(snippets.first?.page == 2)
    }

    @Test func reportsFetchErrors() async {
        let host = uniqueHost()
        MockURLProtocol.enqueue(host: host, [.init(status: 404, body: "nope")])
        let output = await FetchURLTool(store: store(host: host)).run(["url": .string("https://\(host)/missing"), "start": nil])
        #expect(output.isError)
        #expect(output.content.contains("HTTP 404"))
        let bad = await FetchURLTool(store: store(host: host)).run(["url": "ftp://x", "start": nil])
        #expect(bad.isError)
    }
}

// MARK: - Agent loop

struct LookupAgentTests {
    @Test func recordsVerifiedFindingWithCheckedQuote() async throws {
        let host = uniqueHost()
        let url = "https://\(host)/rx"
        MockURLProtocol.enqueue(host: host, [.init(status: 200, body: formularyHTML, headers: ["Content-Type": "text/html"])])
        let client = ScriptedClient([
            .tools([("search_document", ["url": .string(url), "query": "Skyrizi"])]),
            .tools([
                (RecordMedicationTool.name, medicationArgs("skyrizi", confidence: "verified", url: url,
                                                           quote: "SKYRIZI (risankizumab-rzaa)  injection | Tier 4")),
                (RecordDoctorTool.name, ["doctor": "Dr. Ana Lee", "in_network": "unknown", "details": "Directory needs a search form.",
                                         "source_url": nil, "source_quote": nil, "check_url": nil, "confidence": "unknown"]),
            ]),
        ])
        let agent = LookupAgent(client: client, store: DocumentStore(session: MockURLProtocol.session()))
        let result = await agent.run(lookupJob())

        #expect(result.error == nil)
        #expect(result.turns == 2, "stops as soon as everything is recorded")
        let skyrizi = try #require(result.medications.first)
        #expect(skyrizi.medication == "Skyrizi", "names are normalized to the job's spelling")
        #expect(skyrizi.confidence == .verified)
        #expect(skyrizi.validationNote == nil)
        #expect(skyrizi.tierNumber == 4)
        #expect(skyrizi.priorAuthorization == .yes)
        let doctor = try #require(result.doctors.first)
        #expect(doctor.confidence == .unknown)
        #expect(doctor.checkURL == "https://www.example.com/providers", "falls back to the plan's provider directory")
        #expect(result.usage.inputTokens == 200)

        // The search result went back to the model in the second request.
        let secondRequest = try #require(client.requests.last)
        guard case .toolResults(let results) = try #require(secondRequest.messages.last) else {
            Issue.record("expected tool results")
            return
        }
        #expect(results.first?.content.contains("Tier 4") == true)
        #expect(secondRequest.tools.map(\.name).contains(RecordMedicationTool.name))
        #expect(LookupPrompts.task(lookupJob()).contains("Skyrizi"))
        #expect(!LookupPrompts.task(lookupJob()).contains("Pat"), "no family names in prompts")
    }

    @Test func downgradesUnsupportedVerifiedClaims() async throws {
        let client = ScriptedClient([
            .tools([
                (RecordMedicationTool.name, medicationArgs("Skyrizi", confidence: "verified", url: "https://never-fetched.test/x", quote: "Tier 2")),
                (RecordDoctorTool.name, ["doctor": "Dr. Ana Lee", "in_network": "yes", "details": "", "source_url": nil,
                                         "source_quote": nil, "check_url": nil, "confidence": "verified"]),
            ]),
        ])
        let result = await LookupAgent(client: client, store: DocumentStore(session: MockURLProtocol.session())).run(lookupJob())
        #expect(result.medications.first?.confidence == .likely)
        #expect(result.medications.first?.validationNote?.contains("wasn't read") == true)
        #expect(result.doctors.first?.confidence == .likely)
        #expect(result.doctors.first?.validationNote?.contains("without a source URL") == true)
    }

    @Test func nudgesThenFillsUnknowns() async throws {
        let client = ScriptedClient([
            .text("I think it's covered."),
            .tools([(RecordMedicationTool.name, medicationArgs("Skyrizi", confidence: "likely", url: nil, quote: nil))]),
            .text("Done."),
            .text("Really done."),
        ])
        let result = await LookupAgent(client: client, store: DocumentStore(session: MockURLProtocol.session())).run(lookupJob())
        #expect(result.medications.first?.confidence == .likely)
        #expect(result.doctors.first?.confidence == .unknown)
        #expect(result.doctors.first?.details == "Not found during the lookup.")
        #expect(result.log.contains { $0.contains("stopped before recording") })
        // Nudges went to the model as user messages.
        let nudges = client.requests.last?.messages.filter { if case .user(let text) = $0 { text.contains("not recorded") } else { false } }
        #expect(nudges?.count == 2)
    }

    @Test func rejectsUnknownNamesAndBadJSON() async throws {
        let bad = LLMToolCall(id: "c9", name: RecordDoctorTool.name, arguments: .null, rawArguments: "{oops")
        let client = ScriptedClient([
            .tools([(RecordMedicationTool.name, medicationArgs("Ozempic", confidence: "likely", url: nil, quote: nil))]),
            LLMResponse(turn: LLMAssistantTurn(text: "", toolCalls: [bad], providerContent: nil), stopReason: .toolUse,
                        usage: LLMUsage(), model: "scripted"),
        ])
        let result = await LookupAgent(client: client, store: DocumentStore(session: MockURLProtocol.session()), maxTurns: 2)
            .run(lookupJob())
        let toolMessages = client.requests[1].messages.compactMap { message -> [LLMToolResult]? in
            if case .toolResults(let results) = message { return results } else { return nil }
        }
        guard let first = toolMessages.last else {
            Issue.record("expected tool results")
            return
        }
        #expect(first.first?.isError == true)
        #expect(first.first?.content.contains("Use one of: Skyrizi") == true)
        #expect(result.log.contains { $0.contains("limit of 2 steps") })
    }

    @Test func networkErrorsStopWithPartialResults() async {
        let client = ScriptedClient([
            .tools([(RecordMedicationTool.name, medicationArgs("Skyrizi", confidence: "likely", url: nil, quote: nil))]),
        ])
        let result = await LookupAgent(client: client, store: DocumentStore(session: MockURLProtocol.session())).run(lookupJob())
        #expect(result.error != nil)
        #expect(result.medications.first?.confidence == .likely)
        #expect(result.doctors.first?.details.hasPrefix("Lookup stopped early") == true)
    }

    @Test func asksToWrapUpNearTheLimit() async throws {
        let search: (String, JSONValue) = ("search_document", ["url": "https://nowhere.test/x", "query": "Skyrizi"])
        let client = ScriptedClient([.tools([search]), .tools([search]), .tools([search]), .tools([search])])
        _ = await LookupAgent(client: client, store: DocumentStore(session: MockURLProtocol.session()), maxTurns: 4)
            .run(lookupJob())
        let wrapUps = client.requests.last?.messages.compactMap { message -> String? in
            if case .user(let text) = message, text.contains("step") { return text } else { return nil }
        } ?? []
        #expect(wrapUps.count == 2)
        #expect(wrapUps.first?.hasPrefix("You have 3 steps left") == true)
        #expect(wrapUps.last?.hasPrefix("You have 1 step left") == true)
    }

    @Test func trimsOldToolOutput() {
        let long = String(repeating: "x", count: 1_000)
        var messages: [LLMMessage] = [.user("task")]
        for index in 0..<6 {
            messages.append(.assistant(LLMAssistantTurn(text: "", toolCalls: [], providerContent: nil)))
            messages.append(.toolResults([
                LLMToolResult(callID: "f\(index)", name: "fetch_url", content: long, isError: false),
                LLMToolResult(callID: "r\(index)", name: RecordMedicationTool.name, content: long, isError: false),
            ]))
        }
        let trimmed = LookupAgent.trimmed(messages, keep: 4)
        let contents = trimmed.compactMap { message -> [String]? in
            if case .toolResults(let results) = message { return results.map(\.content) } else { return nil }
        }
        #expect(contents.count == 6)
        #expect(contents[0][0].hasPrefix("[Earlier output removed"))
        #expect(contents[1][0].hasPrefix("[Earlier output removed"))
        #expect(contents[0][1] == long, "record receipts are kept")
        #expect(contents[2][0] == long)
    }

    @Test func quotesCopiedFromSearchResultsStillVerify() async throws {
        let host = uniqueHost()
        let url = "https://\(host)/rx"
        MockURLProtocol.enqueue(host: host, [.init(status: 200, body: formularyHTML, headers: ["Content-Type": "text/html"])])
        let store = DocumentStore(session: MockURLProtocol.session())
        _ = try await store.document(for: url)
        let collector = FindingsCollector(job: lookupJob(), store: store)
        let check = await collector.checkSource(url: url, quote: "[Page 3] …SKYRIZI (risankizumab-rzaa) injection…", confidence: .verified)
        #expect(check.confidence == .verified)
        #expect(check.note == nil)
    }

    @Test func squashIgnoresSpacingAndPunctuation() {
        #expect(FindingsCollector.squash("SKYRIZI (risankizumab-rzaa)\n  Tier 4") == "skyrizirisankizumabrzaatier4")
    }
}

// MARK: - MCP

struct MCPTests {
    @Test func exposedNamesAreSafe() {
        #expect(MCPBridgedTool.exposedName(server: "DuckDuckGo search", tool: "search") == "duckduckgo_search__search")
        #expect(MCPBridgedTool.exposedName(server: String(repeating: "a", count: 80), tool: "t").count == 64)
    }

    /// A tiny MCP server written in Python, run through the same stdio path as real servers.
    @Test func talksToStdioServer() async throws {
        let script = """
        import sys, json
        for line in sys.stdin:
            msg = json.loads(line)
            if "id" not in msg: continue
            m = msg["method"]
            if m == "initialize":
                res = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "fake", "version": "1"}}
            elif m == "tools/list":
                res = {"tools": [{"name": "search", "description": "Search the web", "inputSchema": {"type": "object", "properties": {"query": {"type": "string"}}, "required": ["query"]}}]}
            elif m == "tools/call":
                q = msg["params"]["arguments"].get("query", "")
                res = {"content": [{"type": "text", "text": "Results for " + q}], "isError": False}
            else:
                print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "error": {"code": -32601, "message": "no such method"}}), flush=True)
                continue
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": res}), flush=True)
        """
        let url = URL.temporaryDirectory.appending(path: "fake-mcp-\(UUID().uuidString).py")
        try script.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let loaded = await MCPToolLoader.load([MCPServerConfig(name: "Fake Search", command: "python3 -I '\(url.path)'")])
        defer { Task { await MCPToolLoader.stop(loaded) } }
        #expect(loaded.problems.isEmpty, "\(loaded.problems)")
        let tool = try #require(loaded.tools.first)
        #expect(tool.definition.name == "fake_search__search")
        #expect(tool.definition.parameters["required"] == ["query"])
        let output = await tool.run(["query": "FEHB Skyrizi"])
        #expect(output == .ok("Results for FEHB Skyrizi"))
    }

    @Test func reportsServersThatFailToStart() async {
        let loaded = await MCPToolLoader.load([MCPServerConfig(name: "Broken", command: "exit 3")])
        #expect(loaded.tools.isEmpty)
        #expect(loaded.problems.first?.hasPrefix("Broken:") == true)
    }
}
