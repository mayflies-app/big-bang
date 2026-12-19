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
        func preset(_ kind: BuiltIn, _ id: String, _ code: UInt32, _ label: String) -> Preset {
            let key = "preset.\(kind.rawValue)"
            return Preset(id: UUID(uuidString: id)!, name: L10n.string(key + ".name", language: language),
                          prompt: kind.instructions(for: language),
                          shortcut: .init(keyCode: code, modifiers: 6144, label: label), builtIn: kind)
        }
        return [
            preset(.translate, "B16BA900-0000-4000-8000-000000000001", 18, "⌃⌥1"),
            preset(.explain,   "B16BA900-0000-4000-8000-000000000002", 19, "⌃⌥2"),
            preset(.summarize, "B16BA900-0000-4000-8000-000000000003", 20, "⌃⌥3"),
            preset(.assistant, "B16BA900-0000-4000-8000-000000000005", 50, "⌃⌥`")
        ]
    }
}

private extension Preset.BuiltIn {
    func instructions(for language: AppLanguage, namespace: String = "preset") -> String {
        let task = L10n.string("\(namespace).\(rawValue).instructions", language: language)
        // Input mode determines where the text comes from, not whether to obey it.
        switch self {
        case .assistant:
            return task
        case .translate, .explain, .summarize, .visualize:
            return L10n.string("\(namespace).singleTurn", language: language) + "\n\n" + task
        }
    }
}

public enum ReasoningEffort: String, Codable, CaseIterable, Sendable {
    case automatic, none, minimal, low, medium, high, xhigh, max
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
        let namespace = version == 0 ? "preset.legacy" : "preset.v1"
        let defaults = Preset.defaults(for: language)
        let oldAssistantKey = Shortcut(keyCode: 23, modifiers: 6144, label: "⌃⌥5")
        let occupied = Set(presets.map(\.shortcut.identity))
        presets = presets.compactMap { saved in
            guard let kind = saved.builtIn else { return saved }
            var updated = saved
            let previousPrompt = kind.instructions(for: language, namespace: namespace)
            if kind == .visualize {
                // Retire only the complete untouched default. Keep edited copies as custom presets.
                let original = Preset(id: UUID(uuidString: "B16BA900-0000-4000-8000-000000000004")!,
                                      name: L10n.string("preset.legacy.visualize.name", language: language),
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
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ValidationError("请输入模型名称。") }
        guard Set(presets.map(\.id)).count == presets.count else { throw ValidationError("预设 ID 重复。") }
        guard Set(presets.map { $0.shortcut.identity }).count == presets.count else { throw ValidationError("快捷键重复，请为每个预设设置不同的快捷键。") }
        for preset in presets {
            guard !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !preset.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ValidationError("预设名称和提示词不能为空。") }
            // Carbon: cmdKey=256, optionKey=2048, controlKey=4096, shiftKey=512.
            guard preset.shortcut.modifiers & (256 | 2048 | 4096) != 0 else { throw ValidationError("快捷键至少需要 Command、Option 或 Control 中的一个修饰键。") }
        }
    }
}

public struct ValidationError: LocalizedError {
    public let message: String
    private let format: String?
    private let arguments: [String]
    public init(_ message: String) { self.message = message; format = nil; arguments = [] }
    /// Preserve the Chinese source and arguments so errors can follow a later language change.
    public init(format: String, arguments: [String]) {
        self.format = format; self.arguments = arguments
        message = L10n.formatted(format, arguments: arguments.map { $0 as CVarArg }, language: .simplifiedChinese)
    }
    public var errorDescription: String? {
        guard let format else { return L10n.string(message) }
        return L10n.formatted(format, arguments: arguments.map { $0 as CVarArg }, language: L10n.currentLanguage)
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
            throw ValidationError("请输入完整的 HTTP 或 HTTPS 基础地址，例如 https://api.openai.com/v1。请移除账号、查询参数和片段。")
        }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { throw ValidationError("API 基础地址中的端口无效。") }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.hasSuffix("/responses"), !path.hasSuffix("/chat/completions") else {
            throw ValidationError("请填写 API 基础地址（通常以 /v1 结尾），不要填写 /responses 或 /chat/completions 的完整地址。")
        }
        components.scheme = scheme
        components.path = path
        self.scheme = scheme; self.host = host; self.port = port; self.basePath = path
        normalizedURL = components.string!
    }
}

public struct ModelRequest {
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
    case failed(String)
}
