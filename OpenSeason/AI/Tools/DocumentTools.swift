import Foundation

/// fetch_url: reads a page or PDF in chunks, with its links.
struct FetchURLTool: AgentTool {
    let store: DocumentStore
    var chunkSize = 7_000
    var maxLinks = 60

    var definition: LLMToolDefinition {
        LLMToolDefinition(
            name: "fetch_url",
            description: """
            Fetch a web page or PDF and return its text in chunks of about \(chunkSize) characters, plus the page's \
            links (first chunk only, most relevant first: PDFs, drug lists, formularies). PDF text has [Page N] \
            markers. Use links_containing to list only matching links on busy pages. For long documents such as \
            drug lists, prefer search_document. Only use URLs you have seen; never guess one.
            """,
            parameters: ToolSchema.object([
                "url": ToolSchema.string("The http(s) URL to fetch."),
                "start": ToolSchema.nullableInteger("Character offset to start reading from (default 0)."),
                "links_containing": ToolSchema.nullableString("Only list links whose text or URL contains this, e.g. \"pdf\" or \"formulary\"."),
            ], required: ["url", "start", "links_containing"])
        )
    }

    func run(_ arguments: JSONValue) async -> ToolOutput {
        guard let url = arguments["url"]?.stringValue, !url.isEmpty else { return .error("Missing url.") }
        let start = max(0, Int(arguments["start"]?.numberValue ?? 0))
        let filter = arguments["links_containing"]?.stringValue?.nonEmpty
        do {
            let document = try await store.document(for: url)
            return .ok(Self.render(document, start: filter == nil ? start : 0, chunkSize: chunkSize,
                                   maxLinks: maxLinks, linkFilter: filter))
        } catch {
            return .error("Could not fetch \(url): \(error.localizedDescription)")
        }
    }

    /// Words that suggest a link leads to coverage information.
    static let relevantLinkWords = [
        "formulary", "drug list", "drug-list", "druglist", "drug_list", "prescription", "pharmacy", "covered drugs",
        "provider", "directory", "find a doctor", "brochure", "summary of benefits",
    ]

    /// Higher is more relevant: PDFs, drug lists, the plan year.
    static func relevance(_ link: FetchedDocument.Link) -> Int {
        let text = "\(link.text) \(link.url)".lowercased()
        var score = 0
        if link.url.lowercased().contains(".pdf") { score += 3 }
        if relevantLinkWords.contains(where: { text.contains($0) }) { score += 3 }
        if text.contains(String(OPMSource.planYear)) { score += 2 }
        return score
    }

    static func render(_ document: FetchedDocument, start: Int, chunkSize: Int, maxLinks: Int, linkFilter: String? = nil) -> String {
        let text = document.text
        let total = text.count
        let lower = min(start, total)
        let upper = min(lower + chunkSize, total)
        let chunk = String(text.dropFirst(lower).prefix(upper - lower))

        var out = ["URL: \(document.url.absoluteString)", "Title: \(document.title)"]
        if document.isPDF { out.append("Type: PDF") }
        out.append("Characters \(lower)–\(upper) of \(total).")
        out.append("")
        out.append(chunk.isEmpty ? "(no text)" : chunk)
        if upper < total {
            out.append("")
            out.append("[More text: call fetch_url with start=\(upper), or use search_document to find specific terms.]")
        }
        if lower == 0, !document.links.isEmpty {
            var links = document.links
            if let linkFilter {
                links = links.filter { "\($0.text) \($0.url)".localizedCaseInsensitiveContains(linkFilter) }
            }
            // Stable sort: most relevant first, page order otherwise.
            let ranked = links.enumerated()
                .sorted { (relevance($0.element), -$0.offset) > (relevance($1.element), -$1.offset) }
                .map(\.element)
            out.append("")
            out.append(linkFilter.map { "Links containing “\($0)” (\(ranked.count) of \(document.links.count)):" }
                ?? "Links on this page (\(document.links.count), most relevant first):")
            for link in ranked.prefix(maxLinks) {
                out.append("- \(link.text.isEmpty ? "(no text)" : link.text): \(link.url)")
            }
            if ranked.count > maxLinks {
                out.append("- … \(ranked.count - maxLinks) more links not shown; use links_containing to filter.")
            }
        }
        return out.joined(separator: "\n")
    }
}

/// search_document: finds terms inside a (possibly very long) document.
struct SearchDocumentTool: AgentTool {
    let store: DocumentStore
    var maxSnippets = 8
    var context = 350

    var definition: LLMToolDefinition {
        LLMToolDefinition(
            name: "search_document",
            description: """
            Find a word inside ONE document you have a URL for (a page or PDF; it is fetched if needed). This is \
            NOT a web search. Give a single name per call, e.g. "Wegovy", then "semaglutide". Returns short \
            passages around each match, with PDF page numbers. Matching ignores case.
            """,
            parameters: ToolSchema.object([
                "url": ToolSchema.string("The document URL."),
                "query": ToolSchema.string("One word or short name to find, e.g. \"Skyrizi\" or \"risankizumab\"."),
            ], required: ["url", "query"])
        )
    }

    func run(_ arguments: JSONValue) async -> ToolOutput {
        guard let url = arguments["url"]?.stringValue, !url.isEmpty else { return .error("Missing url.") }
        guard let query = arguments["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            return .error("Missing query.")
        }
        do {
            let document = try await store.document(for: url)
            let term = Self.effectiveTerm(document.text, query: query)
            let snippets = Self.search(document.text, query: query, maxSnippets: maxSnippets, context: context)
            guard !snippets.isEmpty else {
                return .ok("No matches for \"\(query)\" in \(document.url.absoluteString) (\(document.text.count) characters searched). "
                    + "This document may not be the drug list; look at its links, or try another name for the drug.")
            }
            let heading = term.lowercased() == query.lowercased()
                ? "\(snippets.count) match(es) for \"\(query)\""
                : "No exact match for \"\(query)\"; \(snippets.count) match(es) for \"\(term)\""
            var out = ["\(heading) in \(document.url.absoluteString):"]
            for snippet in snippets {
                out.append("")
                out.append(snippet.page.map { "[Page \($0)] …\(snippet.text)…" } ?? "…\(snippet.text)…")
            }
            return .ok(out.joined(separator: "\n"))
        } catch {
            return .error("Could not search \(url): \(error.localizedDescription)")
        }
    }

    struct Snippet: Equatable {
        let page: Int?
        let text: String
    }

    /// Words that say nothing about which drug is meant, skipped when falling back from a phrase.
    static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "drug", "drugs", "list", "lists", "plan", "plans", "option", "options",
        "basic", "standard", "high", "blue", "cross", "shield", "service", "benefit", "benefits", "tier", "tiers",
        "formulary", "coverage", "covered", "brochure", "summary", "preferred", "generic", "brand", "pdf", "federal",
    ]

    /// The term actually searched: the whole query if it appears, otherwise the first
    /// meaningful word of it that does (so "Methylphenidate 2027 drug list" finds "Methylphenidate").
    static func effectiveTerm(_ text: String, query: String) -> String {
        if !matches(of: query, in: text).isEmpty { return query }
        let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
            .filter { $0.count >= 4 && !stopWords.contains($0.lowercased()) && Int($0) == nil }
        return words.first { !matches(of: $0, in: text).isEmpty } ?? query
    }

    /// Passages around matches of the effective term.
    static func search(_ text: String, query: String, maxSnippets: Int, context: Int) -> [Snippet] {
        let ranges = matches(of: effectiveTerm(text, query: query), in: text)
        var snippets: [Snippet] = []
        var lastEnd = text.startIndex
        for range in ranges {
            guard snippets.count < maxSnippets else { break }
            let start = text.index(range.lowerBound, offsetBy: -context, limitedBy: text.startIndex) ?? text.startIndex
            guard start >= lastEnd || snippets.isEmpty else { continue } // skip overlaps
            let end = text.index(range.upperBound, offsetBy: context, limitedBy: text.endIndex) ?? text.endIndex
            lastEnd = end
            let passage = text[start..<end]
                .replacingOccurrences(of: "\n", with: " ")
                .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            snippets.append(Snippet(page: page(at: range.lowerBound, in: text), text: passage))
        }
        return snippets
    }

    private static func matches(of needle: String, in text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
            result.append(range)
            searchStart = range.upperBound
        }
        return result
    }

    /// The PDF page number from the nearest "[Page N]" marker before an index.
    private static func page(at index: String.Index, in text: String) -> Int? {
        guard let marker = text.range(of: "[Page ", options: .backwards, range: text.startIndex..<index) else { return nil }
        let digits = text[marker.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }
}
