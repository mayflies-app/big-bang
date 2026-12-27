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
        guard configuration.sharedDocumentPrefix, !modelText.isEmpty,
              let task = defaultTask, Self.documentTasks.contains(where: { $0.kind == task }),
              configuration.includeShortText || modelText.utf8.count >= Self.longTextBytes,
              modelText.range(of: Self.documentMarker, options: [.caseInsensitive, .widthInsensitive]) == nil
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
        try validateInput()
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
        let userText = task.map { modelText + "\n\(Self.documentMarker)=\($0)" } ?? modelText
        var body: [String: Any] = ["model": model, "stream": configuration.streaming]
        // Only a verified follow-up can introduce assistant messages. Its flat snapshot
        // remains ordinary user text if a different preset processes the same note.
        var messages: [[String: Any]] = followUp?.messages ?? [["role": "user", "content": userText]]
        if includeMetadata, configuration.sharedDocumentPrefix, configuration.usesOfficialOpenAIAPI,
           let root = task == nil ? followUp?.materialPrefixBytes : modelText.utf8.count {
            addCacheHints(to: &messages, body: &body, root: root, model: model)
        }

        switch configuration.apiMode {
        case .responses:
            body["instructions"] = rules
            if messages.count == 1, let text = messages.first?["content"] as? String {
                body["input"] = text
            } else {
                body["input"] = messages
            }
            body["store"] = false
            if effort != .automatic { body["reasoning"] = ["effort": effort.rawValue] }
            if !waitsForReasoning { body["max_output_tokens"] = 4096 }
        case .chatCompletions:
            let role = configuration.isOpenAIEndpoint && Self.usesDeveloperRole(model) ? "developer" : "system"
            body["messages"] = [["role": role, "content": rules]] + messages
            if effort != .automatic && thinking != .disabled { body["reasoning_effort"] = effort.rawValue }
            if thinking != .automatic { body["thinking"] = ["type": thinking.rawValue] }
            if includeMetadata && configuration.requestsStreamUsage { body["stream_options"] = ["include_usage": true] }
        }
        return body
    }

    /// Add cache metadata only to the wire representation. Routing and block boundaries
    /// must not fragment local reuse of the same role-separated conversation.
    private func addCacheHints(to messages: inout [[String: Any]], body: inout [String: Any],
                               root: Int, model: String) {
        let explicit = Self.supportsExplicitCaching(model)
        // A short initial selection may grow into a long shared conversation.
        // Count only the stable prefix, excluding the question being composed.
        let turnPrefix = #"{"question":"#
        var bytes = 0, last = 0
        var boundaries: [(index: Int, cut: Int)] = []
        for (index, message) in messages.enumerated() {
            guard let content = message["content"] as? String else { return }
            defer { bytes += content.utf8.count }
            // The next user envelope follows a complete assistant answer. Never split
            // an assistant message or include the changing question in a cache write.
            guard message["role"] as? String == "user", index == 0 || content.hasPrefix(turnPrefix) else { continue }
            let cut = index == 0 ? root : turnPrefix.utf8.count
            guard bytes + cut - last >= Self.longTextBytes else { continue }
            boundaries.append((index, cut))
            if !explicit { break }
            last = bytes + cut
        }
        guard !boundaries.isEmpty else { return }
        body["prompt_cache_key"] = followUp != nil ? "bigbang-followup-v1" :
            "bigbang-document-v2-" + configuration.language.rawValue
        guard explicit else { return }
        body["prompt_cache_options"] = ["mode": "explicit"]
        let type = configuration.apiMode == .responses ? "input_text" : "text"
        // Keep the first reusable prefix and the latest pair for incremental reads
        // and writes. Older blocks keep their text boundaries as the window advances.
        for (offset, boundary) in boundaries.enumerated() {
            guard let content = messages[boundary.index]["content"] as? String else { continue }
            let prefix = String(decoding: content.utf8.prefix(boundary.cut), as: UTF8.self)
            let suffix = String(decoding: content.utf8.dropFirst(boundary.cut), as: UTF8.self)
            var head: [String: Any] = ["type": type, "text": prefix]
            if offset == 0 || offset >= boundaries.count - 2 {
                head["prompt_cache_breakpoint"] = ["mode": "explicit"]
            }
            messages[boundary.index]["content"] = [head, ["type": type, "text": suffix]]
        }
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
