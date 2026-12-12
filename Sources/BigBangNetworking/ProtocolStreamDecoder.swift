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
        case .chatCompletions: return try chat(event, language: language)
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

    private struct ChatChunk: Decodable {
        let choices: [Choice]
        private enum Key: CodingKey { case error, choices }
        init(from decoder: Decoder) throws {
            let event = try decoder.container(keyedBy: Key.self)
            if event.contains(.error), let error = try? APIErrorResponse(from: decoder) { throw error }
            choices = try event.decode([Choice].self, forKey: .choices)
        }
        struct Choice: Decodable {
            let index: Int
            let delta: Delta
            let finishReason: String?
            private enum CodingKeys: String, CodingKey { case index, delta; case finishReason = "finish_reason" }
        }
        struct Delta: Decodable { let content: String?; let refusal: String? }
    }

    private static func chat(_ event: SSEEvent, language: AppLanguage) throws -> [StreamEvent] {
        guard event.name == "message" else { throw SSETransportFailure.invalidEvent }
        let chunk = try JSONDecoder().decode(ChatChunk.self, from: event.data)
        var events: [StreamEvent] = []
        for choice in chunk.choices where choice.index == 0 {
            if let text = choice.delta.content, !text.isEmpty { events.append(.delta(text)) }
            if let refusal = choice.delta.refusal, !refusal.isEmpty { events.append(.delta(refusal)) }
            if let reason = choice.finishReason {
                if reason == "stop" { events.append(.completed) }
                else {
                    // Keep the former SDK's known reasons, without rendering arbitrary provider strings.
                    guard ["length", "content_filter", "tool_calls", "function_call"].contains(reason) else {
                        throw SSETransportFailure.invalidEvent
                    }
                    events.append(.failed(RuntimeTranslations.message("响应未正常完成（\(reason)），已保留部分结果。", language: language)))
                }
                break
            }
        }
        return events
    }
}
