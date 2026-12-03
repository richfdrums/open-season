import Foundation
import WebKit

/// Loads a page in an offscreen WKWebView so JavaScript can build it, then reads
/// the visible text and links. Used when plain HTTP returns almost no text.
@MainActor
final class WebPageRenderer: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    static func render(_ url: URL, settleSeconds: Double = 3, timeout: Double = 40) async throws -> FetchedDocument {
        let renderer = WebPageRenderer()
        return try await renderer.load(url, settleSeconds: settleSeconds, timeout: timeout)
    }

    private func load(_ url: URL, settleSeconds: Double, timeout: Double) async throws -> FetchedDocument {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 1600), configuration: configuration)
        webView.customUserAgent = DocumentStore.userAgent
        webView.navigationDelegate = self

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.finish(DocumentStore.FetchError.unreadable("the page took too long to load"))
        }
        defer { timeoutTask.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            webView.load(URLRequest(url: url))
        }
        // Let scripts finish building the page.
        try await Task.sleep(for: .seconds(settleSeconds))

        let title = (try? await webView.evaluateJavaScript("document.title")) as? String ?? ""
        let text = (try? await webView.evaluateJavaScript("document.body ? document.body.innerText : ''")) as? String ?? ""
        let rawLinks = (try? await webView.evaluateJavaScript(
            "Array.from(document.links).slice(0, 300).map(a => [(a.innerText || '').trim().slice(0, 100), a.href])"
        )) as? [[String]] ?? []
        webView.stopLoading()
        webView.navigationDelegate = nil

        var seen = Set<String>()
        let links = rawLinks.compactMap { pair -> FetchedDocument.Link? in
            guard pair.count == 2, pair[1].hasPrefix("http"), seen.insert(pair[1]).inserted else { return nil }
            return FetchedDocument.Link(text: pair[0], url: pair[1])
        }
        return FetchedDocument(url: webView.url ?? url, title: title, text: text, links: links, isPDF: false, rendered: true)
    }

    /// Resumes the waiting load once: nil for success, or the error.
    private func finish(_ error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(error)
    }
}
