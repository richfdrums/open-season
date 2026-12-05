import Foundation

/// The four OPM files a catalog is built from.
struct OPMFileSet: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case planKey = "plan-key"
        case rates
        case benefits = "plan-benefits"
        case serviceArea = "service-area"
    }

    var files: [Kind: URL]

    var fileNames: [String] { files.values.map(\.lastPathComponent).sorted() }

    func url(_ kind: Kind) throws -> URL {
        guard let url = files[kind] else { throw OPMSource.SourceError.missingFile(kind.rawValue) }
        return url
    }
}

/// Finds and downloads OPM's FEHB public use files.
enum OPMSource {
    static let planYear = 2027

    static var pageURL: URL {
        URL(string: "https://www.opm.gov/healthcare-insurance/healthcare/transparency-in-healthcare/public-use-files/tabs/\(planYear)-puf/")!
    }

    enum SourceError: LocalizedError {
        case missingFile(String)
        case linksNotFound([String])
        case badResponse(URL, Int)

        var errorDescription: String? {
            switch self {
            case .missingFile(let kind): "The OPM \(kind) file is missing."
            case .linksNotFound(let kinds): "Could not find OPM download links for: \(kinds.joined(separator: ", "))."
            case .badResponse(let url, let status): "OPM returned HTTP \(status) for \(url.lastPathComponent)."
            }
        }
    }

    /// File name prefix for a kind, e.g. "2027-fehb-rates_". The underscore keeps
    /// "rates" from matching the separate payroll-rates file.
    static func filePrefix(_ kind: OPMFileSet.Kind) -> String {
        "\(planYear)-fehb-\(kind.rawValue)_"
    }

    /// The copies bundled with the app.
    static func bundledFiles(in bundle: Bundle = .main) throws -> OPMFileSet {
        let urls = bundle.urls(forResourcesWithExtension: "xlsx", subdirectory: nil) ?? []
        return try fileSet(from: urls)
    }

    static func fileSet(from urls: [URL]) throws -> OPMFileSet {
        var files: [OPMFileSet.Kind: URL] = [:]
        for kind in OPMFileSet.Kind.allCases {
            files[kind] = urls
                .filter { $0.lastPathComponent.lowercased().hasPrefix(filePrefix(kind)) }
                .max { $0.lastPathComponent < $1.lastPathComponent }
        }
        let missing = OPMFileSet.Kind.allCases.filter { files[$0] == nil }.map(\.rawValue)
        guard missing.isEmpty else { throw SourceError.linksNotFound(missing) }
        return OPMFileSet(files: files)
    }

    /// Finds the current FEHB file links on OPM's public use files page.
    /// OPM changes the date suffix in file names when it updates a file.
    static func discoverLinks(inHTML html: String, baseURL: URL = pageURL) throws -> [OPMFileSet.Kind: URL] {
        let pattern = #"href\s*=\s*["']([^"']+\.xlsx)["']"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let range = NSRange(html.startIndex..., in: html)
        let hrefs: [String] = regex.matches(in: html, range: range).compactMap { match in
            Range(match.range(at: 1), in: html).map { String(html[$0]) }
        }

        var links: [OPMFileSet.Kind: URL] = [:]
        for kind in OPMFileSet.Kind.allCases {
            let candidates = hrefs.filter { href in
                let lower = href.lowercased()
                return lower.contains("/\(planYear)/fehb/") && (lower as NSString).lastPathComponent.hasPrefix(filePrefix(kind))
            }
            if let best = candidates.max(), let url = URL(string: best, relativeTo: baseURL)?.absoluteURL {
                links[kind] = url
            }
        }
        let missing = OPMFileSet.Kind.allCases.filter { links[$0] == nil }.map(\.rawValue)
        guard missing.isEmpty else { throw SourceError.linksNotFound(missing) }
        return links
    }

    /// Downloads the current files into `directory` (replacing older copies).
    static func download(to directory: URL, session: URLSession = .shared) async throws -> OPMFileSet {
        let (pageData, pageResponse) = try await session.data(for: request(pageURL))
        try check(pageResponse, pageURL)
        let links = try discoverLinks(inHTML: String(decoding: pageData, as: UTF8.self))

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [OPMFileSet.Kind: URL] = [:]
        for (kind, url) in links {
            let (temporary, response) = try await session.download(for: request(url))
            try check(response, url)
            let destination = directory.appending(path: url.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
            files[kind] = destination
        }

        // Remove superseded copies of the same kind.
        let keep = Set(files.values.map(\.lastPathComponent))
        let existing = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in existing where url.pathExtension == "xlsx" && !keep.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        return OPMFileSet(files: files)
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("OpenSeason/0.1 (macOS)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func check(_ response: URLResponse, _ url: URL) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SourceError.badResponse(url, http.statusCode)
        }
    }
}
