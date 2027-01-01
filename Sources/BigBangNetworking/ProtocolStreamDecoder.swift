import Foundation
import BigBangCore

public struct ModelUsage: Sendable, Equatable {
    public let inputTokens: Int
    public let cachedTokens: Int?
    public let outputTokens: Int?

    public init(inputTokens: Int, cachedTokens: Int?, outputTokens: Int?) {
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
    }
}

// Usage is optional. Ignore malformed counters without dropping a valid answer.
// Bound provider-supplied counts before accumulating them across requests.
private extension ModelUsage {
    private enum Key: String, CodingKey {
        case input_tokens, input_tokens_details, output_tokens
        case prompt_tokens, prompt_tokens_details, completion_tokens, cached_tokens
        case prompt_cache_hit_tokens, prompt_cache_miss_tokens
    }
    static func decode<K>(in payload: KeyedDecodingContainer<K>, forKey key: K, mode: APIMode) -> ModelUsage? {
        guard let fields = try? payload.nestedContainer(keyedBy: Key.self, forKey: key) else { return nil }
        // Gateways can expose both field families. Keep the details and the total
        // together, preferring the current protocol's valid input count.
        let prompt = try? fields.decode(UInt32.self, forKey: .prompt_tokens)
        let response = try? fields.decode(UInt32.self, forKey: .input_tokens)
        let chat = prompt != nil && (mode == .chatCompletions || response == nil)
        guard let input = chat ? prompt : response else { return nil }
        let details = try? fields.nestedContainer(keyedBy: Key.self, forKey: chat ? .prompt_tokens_details : .input_tokens_details)
        let output = try? fields.decode(UInt32.self, forKey: chat ? .completion_tokens : .output_tokens)
        var readings = Set<UInt32>()
        if let nested = try? details?.decode(UInt32.self, forKey: .cached_tokens), nested <= input {
            readings.insert(nested)
        }
        if chat {
            // DeepSeek defines prompt_tokens as hits + misses. Ignore individual
            // out-of-range counters. Conflicting valid readings are unmeasured.
            if let hits = try? fields.decode(UInt32.self, forKey: .prompt_cache_hit_tokens), hits <= input {
                readings.insert(hits)
            }
            if let misses = try? fields.decode(UInt32.self, forKey: .prompt_cache_miss_tokens), misses <= input {
                readings.insert(input - misses)
            }
        }
        return ModelUsage(inputTokens: Int(input), cachedTokens: readings.count == 1 ? readings.first.map(Int.init) : nil,
                          outputTokens: output.map(Int.init))
    }
}

enum ModelProtocolFailure: Error { case failed }

/// HTTP bodies and in-band errors can omit the message or carry private text.
/// Retain only a recognized classification, never the payload or an arbitrary code.
struct ProviderFailure: Decodable, Error {
    let key: L10n.Key?
    private enum Field: CodingKey { case code, type }

    init(from decoder: Decoder) {
        let fields = try? decoder.container(keyedBy: Field.self)
        for field in [Field.code, .type] {
            switch try? fields?.decode(String.self, forKey: field) {
            case "invalid_api_key", "authentication_error": key = .apiKeyInvalid
            case "insufficient_quota", "rate_limit_exceeded": key = .apiRateLimit
            case "model_not_found": key = .apiModelUnavailable
            default: continue
            }
            return
        }
        key = nil
    }
}

/// Only protocol semantics live here; framing, HTTP, cancellation and byte budgets are shared.
enum ProtocolStreamDecoder {
    static func events(from event: SSEEvent, mode: APIMode,
                       onUsage: (ModelUsage) -> Void = { _ in }) throws -> [StreamEvent] {
        // Neither a keepalive nor [DONE] proves the model finished successfully.
        if event.data.isEmpty { return [] }
        if event.data.first != UInt8(ascii: "{"),
           String(data: event.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return [] }
        switch mode {
        case .responses:
            let response = try JSONDecoder().decode(Response.self, from: event.data)
            if let usage = response.usage { onUsage(usage) }
            return response.events
        case .chatCompletions:
            guard event.name == "message" else { throw SSETransportFailure.invalidEvent }
            return try chat(event.data, streaming: true, onUsage: onUsage)
        }
    }

    private enum ResponseKey: CodingKey {
        case type, delta, response, status, error, usage, output, incomplete_details, reason
    }

    private static func incompleteError(in response: KeyedDecodingContainer<ResponseKey>) -> AppError {
        let details = try? response.nestedContainer(keyedBy: ResponseKey.self, forKey: .incomplete_details)
        switch try? details?.decode(String.self, forKey: .reason) {
        case "max_output_tokens": return AppError(.apiOutputLimit)
        case "content_filter": return AppError(.apiContentFiltered)
        default: return AppError(.apiIncomplete)
        }
    }

    // Decode the discriminator and only the fields it needs in one pass. Completion
    // can contain the entire response again, including large output and usage arrays.
    private struct Response: Decodable {
        let events: [StreamEvent]
        var usage: ModelUsage?
        init(from decoder: Decoder) throws {
            let event = try decoder.container(keyedBy: ResponseKey.self)
            if let failure = try event.decodeIfPresent(ProviderFailure.self, forKey: .error) { throw failure }
            let type = try event.decode(String.self, forKey: .type)
            switch type {
            case "response.output_text.delta", "response.refusal.delta":
                let text = try event.decode(String.self, forKey: .delta)
                events = text.isEmpty ? [] : [.delta(text)]
            case "response.completed", "response.failed", "response.incomplete":
                guard let response = try? event.nestedContainer(keyedBy: ResponseKey.self, forKey: .response) else {
                    if type == "response.completed" { throw SSETransportFailure.invalidEvent }
                    throw ModelProtocolFailure.failed
                }
                if let failure = try response.decodeIfPresent(ProviderFailure.self, forKey: .error) { throw failure }
                if type == "response.incomplete" {
                    events = [.failed(incompleteError(in: response))]
                    return
                }
                guard type == "response.completed" else { throw ModelProtocolFailure.failed }
                if let status = try response.decodeIfPresent(String.self, forKey: .status), status != "completed" {
                    throw ModelProtocolFailure.failed
                }
                usage = ModelUsage.decode(in: response, forKey: .usage, mode: .responses)
                events = [.completed]
            case "error": throw ProviderFailure(from: decoder)
            default: events = []
            }
        }
    }

    static func events(fromJSON data: Data, mode: APIMode,
                       onUsage: (ModelUsage) -> Void = { _ in }) throws -> [StreamEvent] {
        switch mode {
        case .chatCompletions: return try chat(data, streaming: false, onUsage: onUsage)
        case .responses:
            let response = try JSONDecoder().decode(FullResponse.self, from: data)
            if let usage = response.usage { onUsage(usage) }
            return response.events
        }
    }

    private struct FullResponse: Decodable {
        let events: [StreamEvent]
        var usage: ModelUsage?
        init(from decoder: Decoder) throws {
            let body = try decoder.container(keyedBy: ResponseKey.self)
            let failure = try body.decodeIfPresent(ProviderFailure.self, forKey: .error)
            let status = try body.decodeIfPresent(String.self, forKey: .status)
            // Even an error envelope with no status or output can carry an actionable code.
            if let failure, status != "failed" && status != "incomplete" { throw failure }
            guard let status, let output = try body.decodeIfPresent([Item].self, forKey: .output) else {
                if let failure { throw failure }
                throw SSETransportFailure.invalidEvent
            }
            var updates = output.flatMap(\.events)
            if let failure, updates.isEmpty { throw failure }
            switch status {
            case "completed":
                guard !updates.isEmpty else { throw ModelProtocolFailure.failed }
                usage = ModelUsage.decode(in: body, forKey: .usage, mode: .responses)
                updates.append(.completed)
            case "incomplete" where failure == nil:
                updates.append(.failed(incompleteError(in: body)))
            case "failed", "incomplete":
                updates.append(.failed(AppError(failure?.key ?? .apiIncomplete)))
            default: throw ModelProtocolFailure.failed
            }
            events = updates
        }

        // Reasoning and tool items may have their own content schemas.
        struct Item: Decodable {
            let events: [StreamEvent]
            private enum Key: CodingKey { case type, role, content, text, refusal }
            init(from decoder: Decoder) throws {
                let item = try decoder.container(keyedBy: Key.self)
                guard try item.decode(String.self, forKey: .type) == "message",
                      try item.decodeIfPresent(String.self, forKey: .role) ?? "assistant" == "assistant" else {
                    events = []
                    return
                }
                var blocks = try item.nestedUnkeyedContainer(forKey: .content)
                var output: [StreamEvent] = []
                while !blocks.isAtEnd {
                    let block = try blocks.nestedContainer(keyedBy: Key.self)
                    let text: String
                    switch try block.decode(String.self, forKey: .type) {
                    case "output_text": text = try block.decode(String.self, forKey: .text)
                    case "refusal": text = try block.decode(String.self, forKey: .refusal)
                    default: continue
                    }
                    if !text.isEmpty { output.append(.delta(text)) }
                }
                events = output
            }
        }
    }

    private struct ChatChunk: Decodable {
        let choices: [Choice]
        let usage: ModelUsage?
        private enum Key: CodingKey { case error, choices, usage }
        init(from decoder: Decoder) throws {
            let event = try decoder.container(keyedBy: Key.self)
            if let failure = try event.decodeIfPresent(ProviderFailure.self, forKey: .error) { throw failure }
            usage = ModelUsage.decode(in: event, forKey: .usage, mode: .chatCompletions)
            choices = try event.decode([Choice].self, forKey: .choices)
        }
        struct Choice: Decodable {
            let index: Int
            let delta: Message?
            let message: Message?
            let finishReason: String?
            private enum CodingKeys: String, CodingKey { case index, delta, message; case finishReason = "finish_reason" }
        }
        struct Message: Decodable { let role: String?; let content: String?; let refusal: String? }
    }

    /// OpenAI places usage in a separate chunk with no choices after the stop reason.
    /// A [DONE] sentinel or missing metadata ends the wait without contributing counters.
    static func trailingChatUsage(_ event: SSEEvent) -> ModelUsage? {
        guard event.name == "message", let chunk = try? JSONDecoder().decode(ChatChunk.self, from: event.data),
              chunk.choices.isEmpty else { return nil }
        return chunk.usage
    }

    private static func chat(_ data: Data, streaming: Bool,
                             onUsage: (ModelUsage) -> Void) throws -> [StreamEvent] {
        let chunk = try JSONDecoder().decode(ChatChunk.self, from: data)
        var events: [StreamEvent] = []
        for choice in chunk.choices where choice.index == 0 {
            guard let message = streaming ? choice.delta : choice.message,
                  message.role == nil || message.role == "assistant" else {
                throw SSETransportFailure.invalidEvent
            }
            if let text = message.content, !text.isEmpty { events.append(.delta(text)) }
            if let refusal = message.refusal, !refusal.isEmpty { events.append(.delta(refusal)) }
            if let reason = choice.finishReason {
                // Only known reasons have safe display text. A filter or tool call can end without text.
                switch reason {
                case "stop":
                    guard streaming || !events.isEmpty else { throw ModelProtocolFailure.failed }
                    if let usage = chunk.usage { onUsage(usage) }
                    events.append(.completed)
                case "length": events.append(.failed(AppError(.apiOutputLimit)))
                case "content_filter": events.append(.failed(AppError(.apiContentFiltered)))
                case "tool_calls", "function_call": events.append(.failed(AppError(.apiToolCall)))
                default: throw SSETransportFailure.invalidEvent
                }
                return events
            }
        }
        guard streaming else { throw ModelProtocolFailure.failed }
        return events
    }
}
