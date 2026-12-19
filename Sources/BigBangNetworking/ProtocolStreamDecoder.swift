import Foundation
import OpenAI
import BigBangCore

enum ModelProtocolFailure: Error { case failed }

/// Only protocol semantics live here; framing, HTTP, cancellation and byte budgets are shared.
enum ProtocolStreamDecoder {
    static func events(from event: SSEEvent, mode: APIMode, language: AppLanguage) throws -> [StreamEvent] {
        // Preserve empty SSE keepalives; they carry no protocol JSON or completion evidence.
        if event.data.isEmpty { return [] }
        if event.data.first != UInt8(ascii: "{"),
           String(data: event.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return [] }
        switch mode {
        case .responses: return try JSONDecoder().decode(Response.self, from: event.data).events
        case .chatCompletions:
            guard event.name == "message" else { throw SSETransportFailure.invalidEvent }
            return try chat(event.data, streaming: true, language: language)
        }
    }

    // Decode the discriminator and only the fields it needs in one pass. Completion
    // can contain the entire response again, including large output and usage arrays.
    private struct Response: Decodable {
        let events: [StreamEvent]
        private enum Key: CodingKey { case type, delta, response, status, error }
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
                events = [.completed]
            case "response.failed", "response.incomplete", "error": throw ModelProtocolFailure.failed
            default: events = []
            }
        }
    }

    static func events(fromJSON data: Data, mode: APIMode, language: AppLanguage) throws -> [StreamEvent] {
        switch mode {
        case .chatCompletions: return try chat(data, streaming: false, language: language)
        case .responses:
            let response = try JSONDecoder().decode(FullResponse.self, from: data)
            var events = response.output.flatMap(\.events)
            guard !events.isEmpty else { throw ModelProtocolFailure.failed }
            switch response.status {
            case "completed": events.append(.completed)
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
        private enum Key: CodingKey { case error, status, output }
        init(from decoder: Decoder) throws {
            let body = try decoder.container(keyedBy: Key.self)
            status = try body.decode(String.self, forKey: .status)
            // A failure can still include usable output. Never accept an error as success.
            if status == "completed", body.contains(.error), try !body.decodeNil(forKey: .error) {
                throw ModelProtocolFailure.failed
            }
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
        private enum Key: CodingKey { case error, choices }
        init(from decoder: Decoder) throws {
            let event = try decoder.container(keyedBy: Key.self)
            if event.contains(.error), try !event.decodeNil(forKey: .error) {
                if let error = try? APIErrorResponse(from: decoder) { throw error }
                throw ModelProtocolFailure.failed
            }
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

    private static func chat(_ data: Data, streaming: Bool, language: AppLanguage) throws -> [StreamEvent] {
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
                if reason == "stop" { events.append(.completed) }
                else {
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
