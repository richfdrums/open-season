import Foundation
import SwiftData

enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAICompatible
    case anthropic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAICompatible: "OpenAI-compatible"
        case .anthropic: "Anthropic"
        }
    }
}

/// A saved connection to a model provider. The API key lives in the Keychain.
@Model
final class AIProviderProfile {
    var profileID: UUID
    var name: String
    var kindRaw: String
    var baseURL: String
    /// Optional separate URL for listing models, if not `baseURL/models`.
    var modelsURL: String
    var model: String
    /// "max_tokens" or "max_completion_tokens" (OpenAI-compatible only).
    var maxTokensField: String
    var requiresAPIKey: Bool
    var notes: String
    var createdAt: Date
    /// Changed whenever the Keychain key is saved or removed, so views showing
    /// key status refresh (the Keychain itself isn't observable).
    var keyUpdatedAt: Date?

    init(preset: ProviderPreset, createdAt: Date = .now) {
        self.profileID = UUID()
        self.name = preset.name
        self.kindRaw = preset.kind.rawValue
        self.baseURL = preset.baseURL
        self.modelsURL = preset.modelsURL
        self.model = preset.model
        self.maxTokensField = preset.maxTokensField
        self.requiresAPIKey = preset.requiresAPIKey
        self.notes = preset.notes
        self.createdAt = createdAt
    }

    var kind: ProviderKind {
        get { ProviderKind(rawValue: kindRaw) ?? .openAICompatible }
        set { kindRaw = newValue.rawValue }
    }

    var keychainAccount: String { "provider-\(profileID.uuidString)" }

    var hasAPIKey: Bool {
        _ = keyUpdatedAt // read so SwiftUI re-renders when the key changes
        return Keychain.get(account: keychainAccount)?.isEmpty == false
    }

    /// A Sendable copy of the settings, with the API key read from the Keychain.
    func config(apiKeyOverride: String? = nil) -> ProviderConfig {
        let override = apiKeyOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProviderConfig(
            name: name,
            kind: kind,
            baseURL: baseURL,
            modelsURL: modelsURL,
            model: model,
            maxTokensField: maxTokensField,
            requiresAPIKey: requiresAPIKey,
            apiKey: (override?.isEmpty == false) ? override : Keychain.get(account: keychainAccount)
        )
    }
}

/// Everything needed to build a client, safe to pass between threads.
struct ProviderConfig: Sendable, Hashable {
    var name: String
    var kind: ProviderKind
    var baseURL: String
    var modelsURL: String
    var model: String
    var maxTokensField: String
    var requiresAPIKey: Bool
    var apiKey: String?

    var summary: String { "\(name) · \(model)" }
}

enum LLMClientFactory {
    static func make(_ config: ProviderConfig, transport: HTTPTransport = HTTPTransport()) throws -> any LLMClient {
        let trimmedBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: trimmedBase), baseURL.scheme != nil, baseURL.host() != nil else {
            throw LLMError.invalidURL(config.baseURL)
        }
        let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.requiresAPIKey && (key?.isEmpty ?? true) {
            throw LLMError.missingAPIKey(config.name)
        }
        switch config.kind {
        case .openAICompatible:
            let modelsURL = config.modelsURL.trimmingCharacters(in: .whitespaces)
            return OpenAICompatibleClient(
                baseURL: baseURL,
                modelsURL: modelsURL.isEmpty ? nil : URL(string: modelsURL),
                model: config.model,
                apiKey: key,
                maxTokensField: config.maxTokensField.isEmpty ? "max_tokens" : config.maxTokensField,
                transport: transport
            )
        case .anthropic:
            return AnthropicClient(baseURL: baseURL, model: config.model, apiKey: key ?? "", transport: transport)
        }
    }
}

/// Starting points for new profiles.
struct ProviderPreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let kind: ProviderKind
    let baseURL: String
    let modelsURL: String
    let model: String
    var maxTokensField = "max_tokens"
    let requiresAPIKey: Bool
    let notes: String

    static let openRouter = ProviderPreset(
        id: "openrouter", name: "OpenRouter", kind: .openAICompatible,
        baseURL: "https://openrouter.ai/api/v1", modelsURL: "", model: "deepseek/deepseek-v4.1-flash", requiresAPIKey: true,
        notes: "Hundreds of models with one key, billed from your OpenRouter credits. Avoid “:free” models for this: they're rate-limited and may log prompts. Check OpenRouter's privacy settings for which providers it may use."
    )
    static let bedrockErgo = ProviderPreset(
        id: "bedrock", name: "Amazon Bedrock (Ergo)", kind: .openAICompatible,
        baseURL: "https://bedrock-runtime.us-east-1.amazonaws.com/openai/v1", modelsURL: "",
        model: "us.amazon.ergo-1.0", maxTokensField: "max_completion_tokens", requiresAPIKey: true,
        notes: "Uses a Bedrock API key. Paid per token."
    )
    static let anthropic = ProviderPreset(
        id: "anthropic", name: "Anthropic", kind: .anthropic,
        baseURL: "https://api.anthropic.com", modelsURL: "", model: "claude-opus-5-5", requiresAPIKey: true,
        notes: "Uses an Anthropic Console API key (not a Claude.ai subscription). Paid per token."
    )
    static let custom = ProviderPreset(
        id: "custom", name: "Custom", kind: .openAICompatible,
        baseURL: "", modelsURL: "", model: "", requiresAPIKey: true, notes: ""
    )

    static let all: [ProviderPreset] = [openRouter, anthropic, bedrockErgo, custom]
}

/// What a provider is used for. The choice is stored in UserDefaults by profile ID.
enum AITask: String, CaseIterable, Identifiable, Sendable {
    case lookups
    case reportWriting
    case chat

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lookups: "Drug and doctor lookups"
        case .reportWriting: "Report writing"
        case .chat: "Ask AI chat"
        }
    }

    var defaultsKey: String { "ai.provider.\(rawValue)" }

    /// The assigned profile, or the oldest profile if none is assigned (or it was deleted).
    func profile(from profiles: [AIProviderProfile], defaults: UserDefaults = .standard) -> AIProviderProfile? {
        let assigned = defaults.string(forKey: defaultsKey).flatMap(UUID.init(uuidString:))
        return profiles.first { $0.profileID == assigned } ?? profiles.min { $0.createdAt < $1.createdAt }
    }
}
