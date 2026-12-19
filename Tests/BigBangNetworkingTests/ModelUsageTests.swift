import XCTest
import BigBangCore
import BigBangTestSupport
@testable import BigBangNetworking

final class ModelUsageTests: XCTestCase {
    @MainActor func testUsageDeliveredOnceBeforeCompletion() async throws {
        let fixture = try SSEFixture(); defer { fixture.stop() }
        var config = Configuration()
        config.apiBaseURL = fixture.baseURL
        let request = ModelRequest(text: "responses-lifecycle", instructions: "Translate", configuration: config, apiKey: "")
        let stream = ModelStream()
        let terminal = expectation(description: "completed")
        var samples: [ModelUsage] = []
        try stream.start(request, onUsage: { samples.append($0) }) { event in
            switch event {
            case .delta: XCTAssertTrue(samples.isEmpty)
            case .completed:
                XCTAssertEqual(samples, [.init(inputTokens: 10, cachedTokens: 0, outputTokens: 2)])
                terminal.fulfill()
            case .failed: XCTFail("Unexpected failure"); terminal.fulfill()
            }
        }
        await fulfillment(of: [terminal], timeout: 5)
        stream.cancel()
    }

    func testDeepSeekFinalChunkAndChatJSON() throws {
        let final = """
        {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],
         "usage":{"prompt_tokens":128,"prompt_cache_hit_tokens":64,"completion_tokens":7}}
        """
        var usage: ModelUsage?
        let events = try ProtocolStreamDecoder.events(from: .init(name: "message", data: Data(final.utf8)),
                                                       mode: .chatCompletions, language: .english) { usage = $0 }
        XCTAssertEqual(events, [.completed])
        XCTAssertEqual(usage, .init(inputTokens: 128, cachedTokens: 64, outputTokens: 7))
        let chat = """
        {"choices":[{"index":0,"message":{"content":"ok"},"finish_reason":"stop"}],
         "usage":{"prompt_tokens":100,"prompt_tokens_details":{"cached_tokens":88}}}
        """
        _ = try ProtocolStreamDecoder.events(fromJSON: Data(chat.utf8), mode: .chatCompletions, language: .english) { usage = $0 }
        XCTAssertEqual(usage, .init(inputTokens: 100, cachedTokens: 88, outputTokens: nil))
    }

    func testResponseJSONUsageIsOptionalAndUntrusted() throws {
        for (metadata, expected) in [
            (#"{"input_tokens":10,"input_tokens_details":{"cached_tokens":8},"output_tokens":2}"#,
             ModelUsage(inputTokens: 10, cachedTokens: 8, outputTokens: 2) as ModelUsage?),
            (#"{"input_tokens":10,"input_tokens_details":{"cached_tokens":11},"output_tokens":-1}"#,
             .init(inputTokens: 10, cachedTokens: nil, outputTokens: nil)),
            (#"{"input_tokens":-1}"#, nil), ("null", nil), ("[]", nil)
        ] {
            let body = """
            {"status":"completed","usage":\(metadata),
             "output":[{"type":"message","content":[{"type":"output_text","text":"ok"}]}]}
            """
            var usage: ModelUsage?
            let events = try ProtocolStreamDecoder.events(fromJSON: Data(body.utf8), mode: .responses, language: .english) { usage = $0 }
            XCTAssertEqual(events, [.delta("ok"), .completed])
            XCTAssertEqual(usage, expected)
        }
    }
}
