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
            links (first chunk only). PDF text has [Page N] markers. For long documents such as drug lists, prefer \
            search_document.
            """,
            parameters: ToolSchema.object([
                "url": ToolSchema.string("The http(s) URL to fetch."),
                "start": ToolSchema.nullableInteger("Character offset to start reading from (default 0)."),
            ], required: ["url", "start"])
        )
    }

    func run(_ arguments: JSONValue) async -> ToolOutput {
        guard let url = arguments["url"]?.stringValue, !url.isEmpty else { return .error("Missing url.") }
        let start = max(0, Int(arguments["start"]?.numberValue ?? 0))
        do {
            let document = try await store.document(for: url)
            return .ok(Self.render(document, start: start, chunkSize: chunkSize, maxLinks: maxLinks))
        } catch {
            return .error("Could not fetch \(url): \(error.localizedDescription)")
        }
    }

    static func render(_ document: FetchedDocument, start: Int, chunkSize: Int, maxLinks: Int) -> String {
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
            out.append("")
            out.append("Links on this page:")
            for link in document.links.prefix(maxLinks) {
                out.append("- \(link.text.isEmpty ? "(no text)" : link.text): \(link.url)")
            }
            if document.links.count > maxLinks {
                out.append("- … \(document.links.count - maxLinks) more links not shown")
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
            Search inside a web page or PDF (fetching it if needed) and return short passages around each match, \
            with PDF page numbers. Matching ignores case. Search for brand and generic drug names separately.
            """,
            parameters: ToolSchema.object([
                "url": ToolSchema.string("The document URL."),
                "query": ToolSchema.string("Word or phrase to find, e.g. \"Skyrizi\" or \"risankizumab\"."),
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
            let snippets = Self.search(document.text, query: query, maxSnippets: maxSnippets, context: context)
            guard !snippets.isEmpty else {
                return .ok("No matches for \"\(query)\" in \(document.url.absoluteString) (\(document.text.count) characters searched).")
            }
            var out = ["\(snippets.count) match(es) for \"\(query)\" in \(document.url.absoluteString):"]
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

    /// Passages around matches of the whole phrase; if none, around matches of its longest word.
    static func search(_ text: String, query: String, maxSnippets: Int, context: Int) -> [Snippet] {
        var ranges = matches(of: query, in: text)
        if ranges.isEmpty {
            let words = query.split(separator: " ").map(String.init).filter { $0.count >= 4 }
            if let longest = words.max(by: { $0.count < $1.count }) { ranges = matches(of: longest, in: text) }
        }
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
