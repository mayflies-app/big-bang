import Foundation
import BigBangCore
import OpenAI

extension ModelRequest {
    /// The preset is privileged instruction text. Never substitute the selection into it.
    public func urlRequest() throws -> URLRequest {
        let endpoint = try APIEndpoint(configuration.apiBaseURL)
        guard let url = URL(string: endpoint.normalizedURL + configuration.apiMode.route) else {
            throw URLError(.badURL)
        }
        let thinking = configuration.effectiveThinking
        let effort = configuration.reasoningEffort
        let streams = configuration.streaming
        let waitsForReasoning = thinking == .enabled || (thinking != .disabled && effort != .automatic && effort != .none)
        var request = URLRequest(url: url, timeoutInterval: streams && !waitsForReasoning ? 60 : 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streams ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }

        let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch configuration.apiMode {
        case .responses:
            var body: [String: Any] = [
                "model": model, "instructions": instructions, "input": text, "store": false, "stream": streams
            ]
            if effort != .automatic { body["reasoning"] = ["effort": effort.rawValue] }
            // Reasoning tokens share this limit with visible output. Retain the previous
            // budget for standard requests and let the provider size explicit reasoning.
            if !waitsForReasoning { body["max_output_tokens"] = 4096 }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        case .chatCompletions:
            let instruction: ChatQuery.ChatCompletionMessageParam
            if configuration.isOpenAIEndpoint && Self.usesDeveloperRole(model) {
                instruction = .developer(.init(content: .textContent(instructions)))
            } else {
                instruction = .system(.init(content: .textContent(instructions)))
            }
            let query = ChatQuery(
                messages: [instruction, .user(.init(content: .string(text)))], model: model,
                reasoningEffort: effort == .automatic || thinking == .disabled ? nil : .customValue(effort.rawValue),
                stream: streams, streamOptions: configuration.requestsStreamUsage ? .init(includeUsage: true) : nil
            )
            request.httpBody = try JSONEncoder().encode(ChatBody(query: query, thinking: thinking))
        }
        return request
    }

    private static func usesDeveloperRole(_ model: String) -> Bool {
        let family = model.split(separator: "-").first
        return family == "o1" || family == "o3" || family == "o4" ||
            ["gpt-4.1", "gpt-5", "gpt-6"].contains { model.hasPrefix($0) }
    }

    /// Encode the extension alongside SDK fields without round-tripping user text through JSON.
    private struct ChatBody: Encodable {
        let query: ChatQuery
        let thinking: ThinkingMode
        private enum Key: CodingKey { case thinking }

        func encode(to encoder: Encoder) throws {
            try query.encode(to: encoder)
            if thinking != .automatic {
                var fields = encoder.container(keyedBy: Key.self)
                try fields.encode(["type": thinking.rawValue], forKey: .thinking)
            }
        }
    }
}
