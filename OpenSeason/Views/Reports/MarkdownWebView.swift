import AppKit
import SwiftUI
import WebKit

/// Builds a self-contained HTML page that renders Markdown with the bundled
/// marked + DOMPurify scripts. No network access: a Content Security Policy
/// blocks remote loads, and the page carries everything inline.
enum MarkdownHTML {
    static func page(markdown: String, bundle: Bundle = .main) -> String {
        let css = resource("report", "css", bundle)
        let marked = resource("marked.min", "js", bundle)
        let purify = resource("purify.min", "js", bundle)
        return """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:">
        <style>\(css)</style>
        </head><body><article id="content"></article>
        <script>\(marked)</script>
        <script>\(purify)</script>
        <script>
        (function () {
          const source = \(scriptStringLiteral(markdown));
          const html = DOMPurify.sanitize(marked.parse(source, { gfm: true, breaks: false }));
          const article = document.getElementById('content');
          article.innerHTML = html;
          for (const table of article.querySelectorAll('table')) {
            const wrap = document.createElement('div');
            wrap.className = 'table-wrap';
            table.parentNode.insertBefore(wrap, table);
            wrap.appendChild(table);
          }
        })();
        </script>
        </body></html>
        """
    }

    /// A JavaScript string literal that is safe inside a <script> element.
    static func scriptStringLiteral(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.fragmentsAllowed])) ?? Data("[\"\"]".utf8)
        var json = String(decoding: data, as: UTF8.self)
        json = String(json.dropFirst().dropLast()) // remove [ ]
        return json
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    private static func resource(_ name: String, _ ext: String, _ bundle: Bundle) -> String {
        guard let url = bundle.url(forResource: name, withExtension: ext),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        return text
    }
}

/// Lets toolbar buttons reach the web view (for printing).
@MainActor
final class ReportWebController {
    weak var webView: WKWebView?

    func printReport(title: String) {
        guard let webView, let window = webView.window else { return }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.topMargin = 36
        info.bottomMargin = 36
        info.leftMargin = 36
        info.rightMargin = 36
        info.jobDisposition = .spool
        let operation = webView.printOperation(with: info)
        operation.jobTitle = title
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}

struct MarkdownWebView: NSViewRepresentable {
    let markdown: String
    var controller: ReportWebController?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller?.webView = webView
        guard context.coordinator.loadedMarkdown != markdown else { return }
        context.coordinator.loadedMarkdown = markdown
        webView.loadHTMLString(MarkdownHTML.page(markdown: markdown), baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedMarkdown: String?

        /// Only the generated page loads inside the view. Clicked links open in
        /// the default browser; anything else is blocked.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            if url.scheme == "about" { return .allow }
            if navigationAction.navigationType == .linkActivated,
               let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }
    }
}
