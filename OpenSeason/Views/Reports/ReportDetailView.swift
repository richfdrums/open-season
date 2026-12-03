import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ReportDetailView: View {
    let report: ComparisonReport
    @State private var webController = ReportWebController()
    @State private var exportError: String?

    var body: some View {
        MarkdownWebView(markdown: report.markdown, controller: webController)
            .toolbar {
                ToolbarItemGroup {
                    Button("Copy Markdown", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report.markdown, forType: .string)
                    }
                    .help("Copy the report as Markdown")
                    Button("Export Markdown…", systemImage: "square.and.arrow.up") { exportMarkdown() }
                        .help("Save the report as a Markdown file")
                    Button("Print…", systemImage: "printer") { webController.printReport(title: report.title) }
                        .keyboardShortcut("p", modifiers: .command)
                        .help("Print, or save as PDF from the print dialog")
                }
            }
            .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
    }

    private func exportMarkdown() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(report.title).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try report.markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = error.localizedDescription
        }
    }
}
