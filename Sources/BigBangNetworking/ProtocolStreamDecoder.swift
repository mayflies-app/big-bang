import Foundation
import OpenAI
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
private struct Usage: Decodable {
    let value: ModelUsage?
    private enum Key: String, CodingKey {
        case input_tokens, input_tokens_details, output_tokens
        case prompt_tokens, prompt_tokens_details, completion_tokens, prompt_cache_hit_tokens, cached_tokens
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        let chat = fields.contains(.prompt_tokens)
        guard let input = try? fields.decode(UInt32.self, forKey: chat ? .prompt_tokens : .input_tokens) else {
            value = nil
            return
        }
        let details = try? fields.nestedContainer(keyedBy: Key.self, forKey: chat ? .prompt_tokens_details : .input_tokens_details)
        let cached = (try? fields.decode(UInt32.self, forKey: .prompt_cache_hit_tokens))
            ?? (try? details?.decode(UInt32.self, forKey: .cached_tokens))
        let output = try? fields.decode(UInt32.self, forKey: chat ? .completion_tokens : .output_tokens)
        value = ModelUsage(inputTokens: Int(input), cachedTokens: cached.flatMap { $0 <= input ? Int($0) : nil },
                           outputTokens: output.map { Int($0) })
    }
}

enum ModelProtocolFailure: Error { case failed }

/// Only protocol semantics live here; framing, HTTP, cancellation and byte budgets are shared.
enum ProtocolStreamDecoder {
    static func events(from event: SSEEvent, mode: APIMode, language: AppLanguage,
                       onUsage: (ModelUsage) -> Void = { _ in }) throws -> [StreamEvent] {
        // Preserve empty SSE keepalives; they carry no protocol JSON or completion evidence.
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
            return try chat(event.data, streaming: true, language: language, onUsage: onUsage)
        }
    }

    // Decode the discriminator and only the fields it needs in one pass. Completion
    // can contain the entire response again, including large output and usage arrays.
    private struct Response: Decodable {
        let events: [StreamEvent]
        var usage: ModelUsage?
        private enum Key: CodingKey { case type, delta, response, status, error, usage }
        init(from decoder: Decoder) throws {
            let event = try decoder.container(keyedBy: Key.self)
            switch try event.decode(String.self, forKey: .type) {
            case "response.output_text.delta", "response.refusal.delta":
                let text = try event.decode(String.self, forKey: .delta)
                events = text.isEmpty ? [] : [.delta(text)]
            case "response.completed":
                let response = try event.nestedContainer(keyedBy: Key.self, forKey: .response)
                if let status = try response.decodeIfPresent(String.self, forKey: .status), status != "completed" {
                    throw ModelProtocolFailure.failed
                }
                if response.contains(.error), try !response.decodeNil(forKey: .error) { throw ModelProtocolFailure.failed }
                usage = try? response.decode(Usage.self, forKey: .usage).value
                events = [.completed]
            case "response.failed", "response.incomplete", "error": throw ModelProtocolFailure.failed
            default: events = []
            }
        }
    }

    static func events(fromJSON data: Data, mode: APIMode, language: AppLanguage,
                       onUsage: (ModelUsage) -> Void = { _ in }) throws -> [StreamEvent] {
        switch mode {
        case .chatCompletions: return try chat(data, streaming: false, language: language, onUsage: onUsage)
        case .responses:
            let response = try JSONDecoder().decode(FullResponse.self, from: data)
            var events = response.output.flatMap(\.events)
            guard !events.isEmpty else { throw ModelProtocolFailure.failed }
            switch response.status {
            case "completed":
                if let usage = response.usage { onUsage(usage) }
                events.append(.completed)
            case "incomplete", "failed":
                events.append(.failed(RuntimeTranslations.message("模型响应失败或已达到输出上限。请复制需要保留的内容后重试。", language: language)))
            default: throw ModelProtocolFailure.failed
            }
            return events
        }
    }

    private struct FullResponse: Decodable {
        let status: String
        let output: [Item]
        let usage: ModelUsage?
        private enum Key: CodingKey { case error, status, output, usage }
        init(from decoder: Decoder) throws {
            let body = try decoder.container(keyedBy: Key.self)
            status = try body.decode(String.self, forKey: .status)
            // A failure can still include usable output. Never accept an error as success.
            if status == "completed", body.contains(.error), try !body.decodeNil(forKey: .error) {
                throw ModelProtocolFailure.failed
            }
            usage = try? body.decode(Usage.self, forKey: .usage).value
            output = try body.decode([Item].self, forKey: .output)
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
            if event.contains(.error), try !event.decodeNil(forKey: .error) {
                if let error = try? APIErrorResponse(from: decoder) { throw error }
                throw ModelProtocolFailure.failed
            }
            usage = try? event.decodeIfPresent(Usage.self, forKey: .usage)?.value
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

    private static func chat(_ data: Data, streaming: Bool, language: AppLanguage,
                             onUsage: (ModelUsage) -> Void) throws -> [StreamEvent] {
        let chunk = try JSONDecoder().decode(ChatChunk.self, from: data)
        var events: [StreamEvent] = []
        for choice in chunk.choices where choice.index == 0 {
            guard let message = streaming ? choice.delta : choice.message,
                  streaming || message.role == nil || message.role == "assistant" else {
                throw SSETransportFailure.invalidEvent
            }
            if let text = message.content, !text.isEmpty { events.append(.delta(text)) }
            if let refusal = message.refusal, !refusal.isEmpty { events.append(.delta(refusal)) }
            if let reason = choice.finishReason {
                guard streaming || !events.isEmpty else { throw ModelProtocolFailure.failed }
                if reason == "stop" {
                    if let usage = chunk.usage { onUsage(usage) }
                    events.append(.completed)
                } else {
                    // Keep the former SDK's known reasons, without rendering arbitrary provider strings.
                    guard ["length", "content_filter", "tool_calls", "function_call"].contains(reason) else {
                        throw SSETransportFailure.invalidEvent
                    }
                    events.append(.failed(RuntimeTranslations.message("响应未正常完成（\(reason)），已保留部分结果。", language: language)))
                }
                return events
            }
        }
        guard streaming else { throw ModelProtocolFailure.failed }
        return events
    }
}
