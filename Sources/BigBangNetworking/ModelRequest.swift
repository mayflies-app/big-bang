import Foundation
import BigBangCore

extension ModelRequest {
    /// Exercise the configured protocol with fixed input, without sending a user's text or preset.
    public static func connectionTest(configuration: Configuration, apiKey: String) -> ModelRequest {
        ModelRequest(text: "Ping", instructions: "Reply only with OK.", configuration: configuration, apiKey: apiKey)
    }

    private static let documentTasks: [(kind: Preset.BuiltIn, rule: L10n.Key)] = [
        (.translate, .promptTranslate), (.explain, .promptExplain), (.summarize, .promptSummarize)
    ]
    private static let documentMarker = "BB_DOCUMENT_TASK"
    // A local cost heuristic, independent of any provider's token threshold.
    private static let longTextBytes = 4096

    public var sharedDocumentTask: String? {
        guard configuration.sharedDocumentPrefix,
              let task = defaultTask, Self.documentTasks.contains(where: { $0.kind == task }),
              configuration.includeShortText || text.utf8.count >= Self.longTextBytes,
              text.range(of: Self.documentMarker, options: [.caseInsensitive, .widthInsensitive]) == nil
        else { return nil }
        return task.rawValue
    }

    private var documentInstructions: String {
        // Build only from bundled rules. Edits to other presets must never reach this request.
        let language = configuration.language
        let rules = Self.documentTasks.map { task in
            "\(task.kind.rawValue): " + L10n.string(task.rule, language: language)
        }
        return ([L10n.string(.promptSingleTurn, language: language),
                 L10n.format(.promptDocumentTask, Self.documentMarker, language: language)] + rules)
            .joined(separator: "\n")
    }

    private var waitsForReasoning: Bool {
        let thinking = configuration.effectiveThinking
        let effort = configuration.reasoningEffort
        return thinking == .enabled || (thinking != .disabled && effort != .automatic && effort != .none)
    }

    /// Use the transmitted generation fields, including their exact text bytes. The enclosing
    /// array separates the destination, credential and body. Only its digest survives lookup.
    func resultCacheKeyData() throws -> Data {
        let endpoint = try APIEndpoint(configuration.apiBaseURL)
        return try JSONSerialization.data(withJSONObject: [
            endpoint.normalizedURL + configuration.apiMode.route, apiKey, body(includeMetadata: false)
        ] as [Any], options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The preset is privileged instruction text. Never substitute the selection into it.
    public func urlRequest() throws -> URLRequest {
        try Self.validateAPIKey(apiKey)
        let endpoint = try APIEndpoint(configuration.apiBaseURL)
        guard let url = URL(string: endpoint.normalizedURL + configuration.apiMode.route) else {
            throw URLError(.badURL)
        }
        let streams = configuration.streaming
        var request = URLRequest(url: url, timeoutInterval: streams && !waitsForReasoning ? 60 : 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streams ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body(includeMetadata: true))
        return request
    }

    private func body(includeMetadata: Bool) -> [String: Any] {
        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let thinking = configuration.effectiveThinking
        let effort = configuration.reasoningEffort
        let task = sharedDocumentTask
        let rules = task == nil ? instructions : documentInstructions
        let userText = task.map { text + "\n\(Self.documentMarker)=\($0)" } ?? text
        var body: [String: Any] = ["model": model, "stream": configuration.streaming]
        var content: Any = userText

        if configuration.sharedDocumentPrefix && configuration.usesOfficialOpenAIAPI,
           let boundary = task == nil ? followUpPrefixBytes : text.utf8.count,
           boundary >= Self.longTextBytes {
            if includeMetadata {
                // Routing hints are fixed labels, never derived from selections or credentials.
                body["prompt_cache_key"] = task == nil ? "bigbang-followup-v1" :
                    "bigbang-document-v2-" + configuration.language.rawValue
            }
            if Self.supportsExplicitCaching(model) {
                // Mark only the stable bytes. Both blocks stay inside the same user message.
                let type = configuration.apiMode == .responses ? "input_text" : "text"
                let blocks: [[String: Any]] = [
                    ["type": type, "text": String(decoding: userText.utf8.prefix(boundary), as: UTF8.self),
                     "prompt_cache_breakpoint": ["mode": "explicit"]],
                    ["type": type, "text": String(decoding: userText.utf8.dropFirst(boundary), as: UTF8.self)]
                ]
                body["prompt_cache_options"] = ["mode": "explicit"]
                content = blocks
                if configuration.apiMode == .responses {
                    content = [["role": "user", "content": blocks] as [String: Any]]
                }
            }
        }

        switch configuration.apiMode {
        case .responses:
            body["instructions"] = rules
            body["input"] = content
            body["store"] = false
            if effort != .automatic { body["reasoning"] = ["effort": effort.rawValue] }
            if !waitsForReasoning { body["max_output_tokens"] = 4096 }
        case .chatCompletions:
            let role = configuration.isOpenAIEndpoint && Self.usesDeveloperRole(model) ? "developer" : "system"
            body["messages"] = [["role": role, "content": rules], ["role": "user", "content": content]]
            if effort != .automatic && thinking != .disabled { body["reasoning_effort"] = effort.rawValue }
            if thinking != .automatic { body["thinking"] = ["type": thinking.rawValue] }
            if includeMetadata && configuration.requestsStreamUsage { body["stream_options"] = ["include_usage": true] }
        }
        return body
    }

    // Unknown model aliases keep the ordinary string request until provider support is confirmed.
    private static func supportsExplicitCaching(_ model: String) -> Bool {
        model.wholeMatch(of: #/gpt-(5\.6|6\.1-terra|6\.2-sol|6\.3-astra)(-[0-9]{4}-[0-9]{2}-[0-9]{2})?/#) != nil
    }

    private static func usesDeveloperRole(_ model: String) -> Bool {
        let family = model.split(separator: "-").first
        return family == "o1" || family == "o3" || family == "o4" ||
            ["gpt-4.1", "gpt-5", "gpt-6"].contains { model.hasPrefix($0) }
    }
}
