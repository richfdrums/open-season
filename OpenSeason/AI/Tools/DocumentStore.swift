import Foundation
import PDFKit

/// A fetched web page or PDF, as plain text.
struct FetchedDocument: Sendable {
    struct Link: Sendable, Hashable {
        let text: String
        let url: String
    }

    let url: URL
    let title: String
    /// PDF text has "[Page N]" markers.
    let text: String
    let links: [Link]
    let isPDF: Bool
    let rendered: Bool
}

/// Fetches and caches documents for one agent run, and remembers what was fetched
/// (to check that "verified" findings cite a document the agent actually read).
actor DocumentStore {
    enum FetchError: LocalizedError {
        case badURL(String)
        case http(Int)
        case tooLarge
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .badURL(let url): "Not a valid http(s) URL: \(url)"
            case .http(let status): "The server returned HTTP \(status)."
            case .tooLarge: "The document is too large (over 40 MB)."
            case .unreadable(let detail): "Could not read the document: \(detail)"
            }
        }
    }

    static let maxBytes = 40 * 1024 * 1024
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.0 Safari/605.1.15"

    private let session: URLSession
    private let renderer: (@Sendable (URL) async throws -> FetchedDocument)?
    private var cache: [String: FetchedDocument] = [:]
    private var inFlight: [String: Task<FetchedDocument, Error>] = [:]

    /// - Parameter renderer: renders JavaScript-heavy pages (a WKWebView in the app; nil in tests).
    init(session: URLSession = .shared, renderer: (@Sendable (URL) async throws -> FetchedDocument)? = nil) {
        self.session = session
        self.renderer = renderer
    }

    func document(for urlString: String) async throws -> FetchedDocument {
        let key = Self.normalize(urlString)
        if let cached = cache[key] { return cached }
        if let task = inFlight[key] { return try await task.value }
        guard let url = URL(string: key), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw FetchError.badURL(urlString)
        }
        let task = Task { try await load(url) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let document = try await task.value
        cache[key] = document
        cache[Self.normalize(document.url.absoluteString)] = document
        return document
    }

    /// Documents fetched so far, by normalized URL.
    func fetchedDocuments() -> [String: FetchedDocument] { cache }

    func wasFetched(_ urlString: String) -> FetchedDocument? { cache[Self.normalize(urlString)] }

    static func normalize(_ urlString: String) -> String {
        var text = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http"), !text.isEmpty, !text.contains(" ") { text = "https://\(text)" }
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private func load(_ url: URL) async throws -> FetchedDocument {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/pdf,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        if let status = http?.statusCode, !(200..<300).contains(status) {
            // Some sites refuse non-browser requests; a real browser engine may still work.
            if let renderer, [401, 403, 406, 429].contains(status) { return try await renderer(url) }
            throw FetchError.http(status)
        }
        guard data.count <= Self.maxBytes else { throw FetchError.tooLarge }
        let finalURL = response.url ?? url
        let mime = (http?.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType ?? "").lowercased()

        if mime.contains("pdf") || data.starts(with: Data("%PDF".utf8)) {
            return try Self.pdfDocument(data, url: finalURL)
        }
        let html = String(decoding: data, as: UTF8.self)
        let extracted = HTMLText.extract(html, baseURL: finalURL)
        let document = FetchedDocument(url: finalURL, title: extracted.title, text: extracted.text,
                                       links: extracted.links, isPDF: false, rendered: false)
        // Pages built by JavaScript have almost no text in the raw HTML.
        if extracted.text.count < 600, let renderer {
            if let rendered = try? await renderer(finalURL), rendered.text.count > extracted.text.count {
                return rendered
            }
        }
        return document
    }

    static func pdfDocument(_ data: Data, url: URL) throws -> FetchedDocument {
        guard let pdf = PDFDocument(data: data) else { throw FetchError.unreadable("not a readable PDF") }
        var parts: [String] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string, !text.isEmpty else { continue }
            parts.append("[Page \(index + 1)]\n\(text)")
        }
        let title = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String) ?? url.lastPathComponent
        return FetchedDocument(url: url, title: title, text: parts.joined(separator: "\n\n"), links: [], isPDF: true, rendered: false)
    }
}

/// Plain text and links from HTML, without a browser engine.
enum HTMLText {
    struct Extracted {
        let title: String
        let text: String
        let links: [FetchedDocument.Link]
    }

    static func extract(_ html: String, baseURL: URL) -> Extracted {
        let title = firstMatch(#"<title[^>]*>(.*?)</title>"#, in: html).map { decodeEntities(stripTags($0)) } ?? ""

        var links: [FetchedDocument.Link] = []
        var seen = Set<String>()
        for match in allMatches(#"<a\b[^>]*?href\s*=\s*["']([^"'#][^"']*)["'][^>]*>(.*?)</a>"#, in: html) {
            guard match.count == 2 else { continue }
            let href = decodeEntities(match[0])
            guard !href.lowercased().hasPrefix("javascript:"), !href.lowercased().hasPrefix("mailto:"),
                  let url = URL(string: href, relativeTo: baseURL)?.absoluteURL, url.scheme?.hasPrefix("http") == true
            else { continue }
            let text = collapse(decodeEntities(stripTags(match[1])))
            let absolute = url.absoluteString
            if seen.insert(absolute).inserted {
                links.append(.init(text: String(text.prefix(100)), url: absolute))
            }
        }

        var body = html
        for tag in ["script", "style", "noscript", "svg", "template", "head"] {
            body = body.replacingOccurrences(of: "<\(tag)\\b[^>]*>.*?</\(tag)>", with: " ",
                                             options: [.regularExpression, .caseInsensitive])
        }
        body = body.replacingOccurrences(of: "<!--.*?-->", with: " ", options: .regularExpression)
        body = body.replacingOccurrences(
            of: "<(br|/p|/div|/li|/tr|/h[1-6]|/section|/article|/table|/ul|/ol|/dt|/dd)\\b[^>]*>",
            with: "\n", options: [.regularExpression, .caseInsensitive]
        )
        body = body.replacingOccurrences(of: "</t[dh]>", with: " | ", options: [.regularExpression, .caseInsensitive])
        let text = decodeEntities(stripTags(body))
            .components(separatedBy: .newlines)
            .map(collapse)
            .filter { !$0.isEmpty && $0 != "|" }
            .joined(separator: "\n")
        return Extracted(title: collapse(title), text: text, links: links)
    }

    static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" || $0 == "\r" }).joined(separator: " ")
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        let named = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'",
                     "&apos;": "'", "&reg;": "®", "&trade;": "™", "&copy;": "©", "&mdash;": "—", "&ndash;": "–",
                     "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“", "&hellip;": "…"]
        for (entity, value) in named { result = result.replacingOccurrences(of: entity, with: value) }
        for match in allMatches("&#(x?[0-9a-fA-F]+);", in: result).compactMap(\.first) {
            let scalarValue = match.hasPrefix("x") || match.hasPrefix("X")
                ? UInt32(match.dropFirst(), radix: 16) : UInt32(match)
            if let scalarValue, let scalar = Unicode.Scalar(scalarValue) {
                result = result.replacingOccurrences(of: "&#\(match);", with: String(Character(scalar)))
            }
        }
        return result
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        allMatches(pattern, in: text).first?.first
    }

    /// Capture groups of every match (dot matches newlines, case-insensitive).
    private static func allMatches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }
    }
}
