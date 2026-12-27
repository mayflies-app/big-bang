import Foundation

public struct Shortcut: Codable, Equatable, Hashable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var label: String
    public init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.label = label
    }
    public var identity: String { "\(keyCode):\(modifiers)" }
}

public struct Preset: Codable, Identifiable, Equatable {
    public enum BuiltIn: String, Codable { case translate, explain, summarize, visualize, assistant }
    public var id: UUID
    public var name: String
    public var prompt: String
    public var shortcut: Shortcut
    /// Retains a default preset's identity even after its name, prompt, or shortcut is edited.
    public var builtIn: BuiltIn?
    public var directInput: Bool
    public var customReasoning = false
    public var reasoning = ReasoningSettings()
    public init(id: UUID = UUID(), name: String, prompt: String, shortcut: Shortcut, builtIn: BuiltIn? = nil,
                directInput: Bool? = nil) {
        self.id = id; self.name = name; self.prompt = prompt; self.shortcut = shortcut; self.builtIn = builtIn
        self.directInput = directInput ?? (builtIn == .assistant)
    }
    private enum CodingKeys: String, CodingKey { case id, name, prompt, shortcut, builtIn, directInput, customReasoning, reasoning }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      name: values.decode(String.self, forKey: .name),
                      prompt: values.decode(String.self, forKey: .prompt),
                      shortcut: values.decode(Shortcut.self, forKey: .shortcut),
                      builtIn: values.decodeIfPresent(BuiltIn.self, forKey: .builtIn),
                      directInput: values.decodeIfPresent(Bool.self, forKey: .directInput))
        customReasoning = try values.decodeIfPresent(Bool.self, forKey: .customReasoning) ?? false
        reasoning = try values.decodeIfPresent(ReasoningSettings.self, forKey: .reasoning) ?? ReasoningSettings()
    }
    public static let defaults = makeDefaults(for: .simplifiedChinese)
    private static let englishDefaults = makeDefaults(for: .english)

    public static func defaults(for language: AppLanguage) -> [Preset] {
        switch language {
        case .simplifiedChinese: defaults
        case .english: englishDefaults
        }
    }

    private static func makeDefaults(for language: AppLanguage) -> [Preset] {
        func preset(_ kind: BuiltIn, _ name: L10n.Key, _ instructions: L10n.Key,
                    _ id: String, _ code: UInt32, _ label: String) -> Preset {
            let task = L10n.string(instructions, language: language)
            let prefix = kind == .assistant ? "" : L10n.string(.promptSingleTurn, language: language) + "\n\n"
            return Preset(id: UUID(uuidString: id)!, name: L10n.string(name, language: language),
                          prompt: prefix + task, shortcut: .init(keyCode: code, modifiers: 6144, label: label), builtIn: kind)
        }
        return [
            preset(.translate, .builtinTranslate, .promptTranslate,
                   "B16BA900-0000-4000-8000-000000000001", 18, "⌃⌥1"),
            preset(.explain, .builtinExplain, .promptExplain,
                   "B16BA900-0000-4000-8000-000000000002", 19, "⌃⌥2"),
            preset(.summarize, .builtinSummarize, .promptSummarize,
                   "B16BA900-0000-4000-8000-000000000003", 20, "⌃⌥3"),
            preset(.assistant, .builtinAssistant, .promptAssistant,
                   "B16BA900-0000-4000-8000-000000000005", 50, "⌃⌥`")
        ]
    }
}

public enum ReasoningEffort: String, Codable, CaseIterable, Sendable {
    case automatic, none, minimal, low, medium, high, xhigh, max

    public func title(language: AppLanguage) -> String {
        let key: L10n.Key = switch self {
        case .automatic: .generationDefault
        case .none: .effortOff
        case .minimal: .effortMinimal
        case .low: .effortLow
        case .medium: .effortMedium
        case .high: .effortHigh
        case .xhigh: .effortExtraHigh
        case .max: .effortMaximum
        }
        return L10n.string(key, language: language)
    }
}

public enum ThinkingMode: String, Codable, CaseIterable, Sendable {
    case automatic, enabled, disabled
}

public struct ReasoningSettings: Codable, Equatable, Sendable {
    public var effort: ReasoningEffort = .automatic
    public var thinking: ThinkingMode = .automatic

    public var effectiveThinking: ThinkingMode {
        thinking == .enabled && effort == .none ? .automatic : thinking
    }
}

public enum ResultCacheMode: String, Codable, CaseIterable, Sendable { case off, note, shared }

public struct Configuration: Codable, Equatable {
    public var resultCache: ResultCacheMode = .note
    public var sharedDocumentPrefix = false
    public var includeStreamUsage = false
    public var model = "gpt-4.1-mini"
    public var apiBaseURL = "https://api.openai.com/v1"
    public var apiMode: APIMode = .responses
    public var streaming = true
    public var reasoningEffort: ReasoningEffort = .automatic
    public var thinking: ThinkingMode = .automatic
    public var copyFallback = true
    public var language: AppLanguage
    public var presets: [Preset]
    private let presetPromptVersion = 2
    public init(language: AppLanguage = .preferred()) {
        self.language = language
        presets = Preset.defaults(for: language)
    }
    private enum CodingKeys: String, CodingKey {
        case resultCache, sharedDocumentPrefix, includeStreamUsage
        case model, apiBaseURL, apiMode, streaming, reasoningEffort, thinking
        case copyFallback, language, presets, presetPromptVersion
    }
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        resultCache = try values.decodeIfPresent(ResultCacheMode.self, forKey: .resultCache) ?? resultCache
        sharedDocumentPrefix = try values.decodeIfPresent(Bool.self, forKey: .sharedDocumentPrefix) ?? sharedDocumentPrefix
        includeStreamUsage = try values.decodeIfPresent(Bool.self, forKey: .includeStreamUsage) ?? includeStreamUsage
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? model
        apiBaseURL = try values.decodeIfPresent(String.self, forKey: .apiBaseURL) ?? apiBaseURL
        apiMode = try values.decodeIfPresent(APIMode.self, forKey: .apiMode) ?? apiMode
        streaming = try values.decodeIfPresent(Bool.self, forKey: .streaming) ?? streaming
        reasoningEffort = try values.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort) ?? reasoningEffort
        thinking = try values.decodeIfPresent(ThinkingMode.self, forKey: .thinking) ?? thinking
        copyFallback = try values.decodeIfPresent(Bool.self, forKey: .copyFallback) ?? copyFallback
        language = try values.decodeIfPresent(AppLanguage.self, forKey: .language) ?? language
        presets = try values.decodeIfPresent([Preset].self, forKey: .presets) ?? Preset.defaults(for: language)
        let version = try values.decodeIfPresent(Int.self, forKey: .presetPromptVersion) ?? 0
        if version < presetPromptVersion { upgradePresets(from: version) }
    }

    private mutating func upgradePresets(from version: Int) {
        // Only exact historical values may replace persisted text. Never fall back to another language.
        let history = LocalizationResources.catalog(language: language.rawValue, table: "PresetHistory", bundle: L10n.resourceBundle)
        guard let boundary = history["v\(version).singleTurn"] else { return }
        let defaults = Preset.defaults(for: language)
        let oldAssistantKey = Shortcut(keyCode: 23, modifiers: 6144, label: "⌃⌥5")
        let occupied = Set(presets.map(\.shortcut.identity))
        presets = presets.compactMap { saved in
            guard let kind = saved.builtIn else { return saved }
            var updated = saved
            guard let task = history["v\(version).\(kind.rawValue)"] else { return saved }
            let previousPrompt = kind == .assistant ? task : boundary + "\n\n" + task
            if kind == .visualize {
                // Retire only the complete untouched default. Keep edited copies as custom presets.
                guard let name = history["visualize.name"] else { return saved }
                let original = Preset(id: UUID(uuidString: "B16BA900-0000-4000-8000-000000000004")!,
                                      name: name,
                                      prompt: previousPrompt, shortcut: .init(keyCode: 21, modifiers: 6144, label: "⌃⌥4"),
                                      builtIn: .visualize)
                if saved == original { return nil }
                updated.builtIn = nil
                return updated
            }
            guard let current = defaults.first(where: { $0.builtIn == kind && $0.id == saved.id }) else { return saved }
            if saved.prompt == previousPrompt { updated.prompt = current.prompt }
            if kind == .assistant, saved.shortcut == oldAssistantKey, !occupied.contains(current.shortcut.identity) {
                updated.shortcut = current.shortcut
            }
            return updated
        }
    }

    public var isOpenAIEndpoint: Bool { (try? APIEndpoint(apiBaseURL).host.lowercased()) == "api.openai.com" }
    // Restrict automatic provider extensions to the official API. Other services can opt in.
    public var usesOfficialOpenAIAPI: Bool {
        guard let endpoint = try? APIEndpoint(apiBaseURL) else { return false }
        return endpoint.scheme == "https" && endpoint.host.lowercased() == "api.openai.com" &&
            endpoint.port == 443 && endpoint.basePath == "/v1"
    }
    public var requestsStreamUsage: Bool {
        streaming && apiMode == .chatCompletions && (usesOfficialOpenAIAPI || includeStreamUsage)
    }
    public var requiresAPIKey: Bool { isOpenAIEndpoint }
    // The top-level thinking object is a provider extension, separate from OpenAI effort.
    public var allowsThinkingExtension: Bool { apiMode == .chatCompletions && !isOpenAIEndpoint }
    // Keep the existing top-level keys for saved global settings.
    public var reasoning: ReasoningSettings {
        get { ReasoningSettings(effort: reasoningEffort, thinking: thinking) }
        set { reasoningEffort = newValue.effort; thinking = newValue.thinking }
    }
    public var effectiveThinking: ThinkingMode {
        allowsThinkingExtension ? reasoning.effectiveThinking : .automatic
    }

    public func validate() throws {
        _ = try APIEndpoint(apiBaseURL)
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.validationModelRequired) }
        guard Set(presets.map(\.id)).count == presets.count else { throw AppError(.validationDuplicatePreset) }
        guard Set(presets.map { $0.shortcut.identity }).count == presets.count else { throw AppError(.validationDuplicateShortcut) }
        for preset in presets {
            guard !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !preset.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.validationPresetRequired) }
            // Carbon: cmdKey=256, optionKey=2048, controlKey=4096, shiftKey=512.
            guard preset.shortcut.modifiers & (256 | 2048 | 4096) != 0 else { throw AppError(.validationShortcutModifier) }
        }
    }
}

public enum APIMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case responses
    case chatCompletions
    public var id: String { rawValue }
    public var title: String { self == .responses ? "Responses" : "Chat Completions" }
    public var route: String { self == .responses ? "/responses" : "/chat/completions" }
}

/// A base URL, including the provider's API prefix; never a complete operation URL.
public struct APIEndpoint: Equatable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int
    public let basePath: String
    public let normalizedURL: String
    public init(_ rawValue: String) throws {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: { $0.isWhitespace }),
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.url != nil else {
            throw AppError(.validationBaseURL)
        }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { throw AppError(.validationPort) }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.hasSuffix("/responses"), !path.hasSuffix("/chat/completions") else {
            throw AppError(.validationBaseRoute)
        }
        components.scheme = scheme
        components.path = path
        self.scheme = scheme; self.host = host; self.port = port; self.basePath = path
        normalizedURL = components.string!
    }
}

public struct ModelRequest {
    /// An empty key is optional for some services. A supplied token must fit in a single Bearer header.
    public static func validateAPIKey(_ key: String) throws {
        guard key.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            throw AppError(.validationAPIKey)
        }
    }

    public let text: String
    public let instructions: String
    public let configuration: Configuration
    public let apiKey: String
    public private(set) var defaultTask: Preset.BuiltIn?
    public init(text: String, preset: Preset, configuration: Configuration, apiKey: String) {
        var requestConfiguration = configuration
        if preset.customReasoning { requestConfiguration.reasoning = preset.reasoning }
        self.init(text: text, instructions: preset.prompt, configuration: requestConfiguration, apiKey: apiKey)
        if let kind = preset.builtIn,
           Preset.defaults(for: configuration.language).contains(where: {
               $0.id == preset.id && $0.builtIn == kind && $0.prompt.utf8.elementsEqual(preset.prompt.utf8)
           }) {
            defaultTask = kind
        }
    }

    public init(text: String, instructions: String, configuration: Configuration, apiKey: String) {
        self.text = text; self.instructions = instructions; self.configuration = configuration; self.apiKey = apiKey
    }
}

public enum StreamEvent: Equatable, Sendable {
    case delta(String)
    case completed
    case failed(AppError)
}
