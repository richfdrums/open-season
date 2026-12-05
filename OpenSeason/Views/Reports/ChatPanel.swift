import AppKit
import SwiftData
import SwiftUI

/// Streams "Ask AI" answers for one report and saves the conversation on it.
/// Lives with the report view, so an answer keeps coming while the panel is closed.
@MainActor
@Observable
final class ChatSession {
    /// The reply so far, while one is streaming (with family labels, not names).
    private(set) var streamingText: String?
    private(set) var error: String?
    private var task: Task<Void, Never>?

    var isResponding: Bool { task != nil }

    func ask(_ question: String, report: ComparisonReport, context: ModelContext,
             profiles: [AIProviderProfile], overrides: [OverrideValue]) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isResponding, !question.isEmpty, let snapshot = report.snapshot else { return }
        let input = ReportComposer.writerInput(for: snapshot, lookups: report.lookupRun, overrides: overrides)
        report.chat.append(ChatMessage(role: .user, text: ReportChat.anonymize(question, aliases: input.aliases)))
        try? context.save()
        respond(report: report, context: context, profiles: profiles, input: input)
    }

    /// Asks again after a failed reply.
    func retry(report: ComparisonReport, context: ModelContext, profiles: [AIProviderProfile], overrides: [OverrideValue]) {
        guard !isResponding, report.chat.last?.role == .user, let snapshot = report.snapshot else { return }
        let input = ReportComposer.writerInput(for: snapshot, lookups: report.lookupRun, overrides: overrides)
        respond(report: report, context: context, profiles: profiles, input: input)
    }

    func stop() {
        task?.cancel()
    }

    func clear(report: ComparisonReport, context: ModelContext) {
        stop()
        error = nil
        report.chat = []
        try? context.save()
    }

    private func respond(report: ComparisonReport, context: ModelContext, profiles: [AIProviderProfile],
                         input: (markdown: String, aliases: [String: String])) {
        error = nil
        guard let config = AITask.chat.profile(from: profiles)?.config() else {
            error = "Add an AI provider in Settings → AI first."
            return
        }
        let client: any LLMClient
        do {
            client = try LLMClientFactory.make(config)
        } catch {
            self.error = error.localizedDescription
            return
        }
        let request = ReportChat.request(
            report: input.markdown, messages: report.chat,
            sessionID: "chat-\(Int(report.createdAt.timeIntervalSince1970))",
            market: report.snapshot?.resolvedMarket ?? .fehb
        )
        streamingText = ""
        task = Task {
            var text = ""
            var final: LLMResponse?
            do {
                for try await event in client.stream(request) {
                    switch event {
                    case .text(let delta):
                        text += delta
                        streamingText = text
                    case .done(let response):
                        final = response
                    }
                }
                try Task.checkCancellation()
                if final?.stopReason == .refusal, text.isEmpty { throw LLMError.refusal }
                if text.isEmpty { throw LLMError.badResponse("the model returned no answer") }
                report.chat.append(ChatMessage(
                    role: .assistant, text: text, model: final?.model, usage: final?.usage,
                    incomplete: final?.stopReason == .maxTokens ? true : nil
                ))
            } catch {
                if !text.isEmpty {
                    report.chat.append(ChatMessage(role: .assistant, text: text, model: final?.model, incomplete: true))
                }
                if !Task.isCancelled {
                    self.error = "Couldn't get an answer: \(error.localizedDescription)"
                }
            }
            try? context.save()
            streamingText = nil
            task = nil
        }
    }
}

struct ChatPanel: View {
    let report: ComparisonReport
    let session: ChatSession

    @Environment(\.modelContext) private var context
    @Query(sort: \AIProviderProfile.createdAt) private var profiles: [AIProviderProfile]
    @Query private var overrides: [FindingOverride]
    @State private var draft = ""
    @State private var confirmClear = false
    @FocusState private var inputFocused: Bool

    private static let bottomID = "bottom"
    private static let suggestions = [
        "Which plan costs us least in a bad year?",
        "Which of our medications need prior approval, and on which plans?",
        "What should we double-check before switching plans?",
        "Explain the deductible and out-of-pocket differences in plain English.",
    ]

    var body: some View {
        let messages = report.chat
        let aliases = report.snapshot?.anonymized().aliases ?? [:]
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty && session.streamingText == nil {
                            intro
                        }
                        ForEach(messages) { message in
                            MessageBubble(message: message, aliases: aliases)
                        }
                        if let streaming = session.streamingText {
                            MessageBubble(message: ChatMessage(role: .assistant, text: streaming), aliases: aliases, isStreaming: true)
                        }
                        if let error = session.error {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                    .font(.callout)
                                if messages.last?.role == .user {
                                    Button("Try Again") {
                                        session.retry(report: report, context: context, profiles: profiles,
                                                      overrides: overrides.map(\.value))
                                    }
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .padding(12)
                }
                .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                .onChange(of: messages.count) { _, _ in
                    withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
                .onChange(of: session.streamingText) { _, _ in
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
            Divider()
            inputBar
            footer(messages)
        }
        .onAppear { inputFocused = true }
        .confirmationDialog("Clear this chat?", isPresented: $confirmClear) {
            Button("Clear Chat", role: .destructive) { session.clear(report: report, context: context) }
        } message: {
            Text("The questions and answers for this report are deleted.")
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ask about this report")
                .font(.headline)
            Text("Answers come from this report's numbers and findings, plus general insurance knowledge. The AI doesn't browse the web here.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(Self.suggestions, id: \.self) { suggestion in
                Button {
                    send(suggestion)
                } label: {
                    Text(suggestion)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(session.isResponding)
            }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask about this report…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($inputFocused)
                .onSubmit { send(draft) }
            if session.isResponding {
                Button {
                    session.stop()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .help("Stop the answer")
            } else {
                Button {
                    send(draft)
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : Color.accentColor)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (Return). Option-Return adds a line.")
            }
        }
        .padding(10)
    }

    private func footer(_ messages: [ChatMessage]) -> some View {
        let profile = AITask.chat.profile(from: profiles)
        let costs = messages.compactMap { $0.usage?.cost }
        let total = costs.reduce(0, +).formatted(.currency(code: "USD").precision(.fractionLength(2...4)))
        let costNote = costs.isEmpty ? "" : " This chat: \(total)."
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.map { "\($0.name) · \($0.model)" } ?? "No AI provider. Add one in Settings → AI.")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Names are sent as labels like “Spouse (49)”." + costNote)
            }
            Spacer()
            Button("Clear", systemImage: "trash") { confirmClear = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(messages.isEmpty && session.streamingText == nil)
                .help("Clear this chat")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private func send(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !session.isResponding else { return }
        session.ask(text, report: report, context: context, profiles: profiles, overrides: overrides.map(\.value))
        draft = ""
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    let aliases: [String: String]
    var isStreaming = false

    var body: some View {
        let isUser = message.role == .user
        let text = ReportChat.displayText(message.text, aliases: aliases)
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            if text.isEmpty && isStreaming {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…").foregroundStyle(.secondary)
                }
                .padding(10)
            } else {
                Text(ReportChat.attributed(text))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(
                        isUser ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
            }
            if message.incomplete == true {
                Text("Stopped before finishing.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !isUser, let model = message.model {
                Text(model + (message.usage?.cost.map { " · " + $0.formatted(.currency(code: "USD").precision(.fractionLength(2...4))) } ?? ""))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}
