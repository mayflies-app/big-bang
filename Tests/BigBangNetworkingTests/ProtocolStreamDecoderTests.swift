import Foundation
import XCTest
import BigBangCore
@testable import BigBangNetworking

final class ProtocolStreamDecoderTests: XCTestCase {
    private func decode(_ json: String, mode: APIMode = .chatCompletions) throws -> [StreamEvent] {
        try ProtocolStreamDecoder.events(from: .init(name: "message", data: Data(json.utf8)), mode: mode)
    }

    func testJSONOnlyRendersVisibleAssistantBlocksAndRefusals() throws {
        let response = """
        {"status":"completed","output":[
          {"type":"reasoning","content":[{"type":"output_text","text":"hidden"}]},
          {"type":"message","role":"user","content":[{"type":"output_text","text":"echo"}]},
          {"type":"message","role":"assistant","content":[{"type":"output_text","text":"one"},
            {"type":"reasoning_text","text":"hidden"},{"type":"refusal","refusal":"two"}]}]}
        """
        let chat = """
        {"choices":[{"index":0,"message":{"content":null,"thinking":"private","refusal":"two"},"finish_reason":"stop"}]}
        """
        XCTAssertEqual(try ProtocolStreamDecoder.events(fromJSON: Data(response.utf8), mode: .responses),
                       [.delta("one"), .delta("two"), .completed])
        XCTAssertEqual(try ProtocolStreamDecoder.events(fromJSON: Data(chat.utf8), mode: .chatCompletions),
                       [.delta("two"), .completed])
    }

    func testFailedResponseKeepsVisibleTextButNeverProviderError() throws {
        for status in ["failed", "incomplete", "completed"] {
            let body = """
            {"status":"\(status)","error":{"message":"private"},"output":[
              {"type":"message","role":"assistant","content":[{"type":"output_text","text":"partial"}]}]}
            """
            let decode = { try ProtocolStreamDecoder.events(fromJSON: Data(body.utf8), mode: .responses) }
            if status == "completed" {
                XCTAssertThrowsError(try decode())
            } else {
                let events = try decode()
                XCTAssertEqual(events.first, .delta("partial"))
                guard case .failed(let failure) = events.last else { return XCTFail("Expected failure") }
                let message = failure.message(language: .english)
                XCTAssertFalse(message.contains("private"))
            }
        }
    }

    func testJSONRejectsMissingTerminalEvidenceErrorsAndReasoningOnly() {
        for (mode, body) in [
            (APIMode.responses, #"{"status":"completed","output":[{"type":"reasoning"}]}"#),
            (.responses, #"{"status":"completed","error":{"message":"private"},"output":[]}"#),
            (.chatCompletions, #"{"choices":[{"index":0,"message":{"content":"text"}}]}"#),
            (.chatCompletions, #"{"choices":[{"index":0,"message":{"reasoning_content":"hidden"},"finish_reason":"stop"}]}"#),
            (.chatCompletions, #"{"error":"private","choices":[{"index":0,"message":{"content":"text"},"finish_reason":"stop"}]}"#)
        ] {
            XCTAssertThrowsError(try ProtocolStreamDecoder.events(fromJSON: Data(body.utf8), mode: mode))
        }
    }

    func testChatConsumesOnlyChoiceZeroWithoutUnrelatedProviderMetadata() throws {
        XCTAssertEqual(try decode("""
        {"choices":[{"index":1,"delta":{"content":"other choice"},"finish_reason":"stop"},
                    {"index":0,"delta":{"role":"assistant","content":"visible"},"finish_reason":null}],
         "provider_metadata":{"unknown":{"value":42}}}
        """), [.delta("visible")])
    }

    func testChatRejectsExplicitNonAssistantRolesBeforeForwardingText() {
        XCTAssertThrowsError(try decode(#"{"choices":[{"index":0,"delta":{"role":"user","content":"echo"},"finish_reason":"stop"}]}"#))
        XCTAssertThrowsError(try decode(#"{"choices":[{"index":0,"delta":{"role":"tool"}}]}"#))
        let json = #"{"choices":[{"index":0,"message":{"role":"user","content":"echo"},"finish_reason":"stop"}]}"#
        XCTAssertThrowsError(try ProtocolStreamDecoder.events(fromJSON: Data(json.utf8), mode: .chatCompletions))
    }

    func testChatRoleAndUsageEventsCarryNoTextOrCompletion() throws {
        XCTAssertEqual(try decode("""
        {"choices":[{"index":0,"delta":{"role":"assistant"},"finish_reason":null}]}
        """), [])
        XCTAssertEqual(try decode("""
        {"choices":[],"usage":{"input_tokens":7,"provider_extension":true}}
        """), [])
    }

    func testChatCacheCountersAreValidatedBeforeChoosingAReading() throws {
        for (fields, expected): (String, Int?) in [
            (#""prompt_cache_hit_tokens":129,"prompt_tokens_details":{"cached_tokens":64}"#, 64),
            (#""prompt_cache_hit_tokens":0,"prompt_tokens_details":{"cached_tokens":-1}"#, 0),
            (#""prompt_cache_miss_tokens":16"#, 112),
            (#""prompt_cache_miss_tokens":128"#, 0),
            (#""prompt_cache_miss_tokens":0"#, 128),
            (#""prompt_cache_miss_tokens":129"#, nil),
            (#""prompt_cache_hit_tokens":64,"prompt_cache_miss_tokens":129"#, 64),
            (#""prompt_tokens_details":{"cached_tokens":64},"prompt_cache_miss_tokens":64"#, 64),
            (#""prompt_cache_hit_tokens":64,"prompt_tokens_details":{"cached_tokens":0}"#, nil),
            (#""prompt_cache_hit_tokens":64,"prompt_cache_miss_tokens":63"#, nil),
            (#""prompt_tokens_details":{"cached_tokens":64},"prompt_cache_miss_tokens":0"#, nil),
            (#""prompt_cache_hit_tokens":-1,"prompt_cache_miss_tokens":4294967296"#, nil),
            (#""prompt_tokens_details":{"cached_tokens":null}"#, nil)
        ] {
            let usage = #"{"prompt_tokens":128,"completion_tokens":5,\#(fields)}"#
            let sample = ModelUsage(inputTokens: 128, cachedTokens: expected, outputTokens: 5)
            let body = #"{"choices":[{"index":0,"message":{"content":"ok"},"finish_reason":"stop"}],"usage":\#(usage)}"#
            var reported: [ModelUsage] = []
            let events = try ProtocolStreamDecoder.events(fromJSON: Data(body.utf8), mode: .chatCompletions) {
                reported.append($0)
            }
            XCTAssertEqual(events, [.delta("ok"), .completed])
            XCTAssertEqual(reported, [sample], fields)
            let tail = #"{"choices":[],"usage":\#(usage)}"#
            let event = SSEEvent(name: "message", data: Data(tail.utf8))
            XCTAssertEqual(ProtocolStreamDecoder.trailingChatUsage(event), sample, fields)
        }
    }

    func testUsagePrefersTheCurrentProtocolWithoutMixingDifferentTotals() throws {
        let both = #""input_tokens":60,"input_tokens_details":{"cached_tokens":10},"output_tokens":3,"prompt_tokens":128,"prompt_cache_hit_tokens":64,"completion_tokens":5"#
        for (fields, response, chat) in [
            (both, ModelUsage(inputTokens: 60, cachedTokens: 10, outputTokens: 3),
             ModelUsage(inputTokens: 128, cachedTokens: 64, outputTokens: 5)),
            (#""prompt_tokens":null,"prompt_cache_miss_tokens":5,"input_tokens":60,"output_tokens":3"#,
             ModelUsage(inputTokens: 60, cachedTokens: nil, outputTokens: 3),
             ModelUsage(inputTokens: 60, cachedTokens: nil, outputTokens: 3))
        ] {
            let completed = #"{"type":"response.completed","response":{"status":"completed","usage":{\#(fields)}}}"#
            let stopped = #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{\#(fields)}}"#
            for (mode, json, expected) in [(APIMode.responses, completed, response), (.chatCompletions, stopped, chat)] {
                var samples: [ModelUsage] = []
                let event = SSEEvent(name: "message", data: Data(json.utf8))
                let output = try ProtocolStreamDecoder.events(from: event, mode: mode) { samples.append($0) }
                XCTAssertEqual(output, [.completed])
                XCTAssertEqual(samples, [expected])
            }
        }
    }

    func testChatOutputLimitPreservesTextInTheTerminalChunk() throws {
        let events = try decode("""
        {"choices":[{"index":0,"delta":{"content":"partial result"},"finish_reason":"length"}]}
        """)
        XCTAssertEqual(events.first, .delta("partial result"))
        XCTAssertEqual(events.count, 2)
        guard case .failed(let failure) = events.last else { return XCTFail("Output limit must fail") }
        XCTAssertEqual(failure.message(language: .english), "The answer reached the output limit. Ask for a shorter answer or split the text into sections.")
    }

    func testChatFinishReasonsAreLocalizedEvenWithoutVisibleText() throws {
        for (reason, english, chinese) in [
            ("length", "output limit", "输出上限"),
            ("content_filter", "content filter", "内容过滤"),
            ("tool_calls", "tool", "工具"),
            ("function_call", "tool", "工具")
        ] {
            for streaming in [true, false] {
                let part = streaming ? "delta" : "message"
                let json = """
                {"choices":[{"index":0,"\(part)":{"content":null},"finish_reason":"\(reason)"}]}
                """
                let events = try streaming ? decode(json) :
                    ProtocolStreamDecoder.events(fromJSON: Data(json.utf8), mode: .chatCompletions)
                guard case .failed(let error) = events.last else { return XCTFail(reason) }
                XCTAssertTrue(error.message(language: .english).contains(english), reason)
                XCTAssertTrue(error.message(language: .simplifiedChinese).contains(chinese), reason)
                for language in AppLanguage.allCases {
                    XCTAssertFalse(error.message(language: language).contains(reason), reason)
                }
            }
        }
    }

    func testUnknownFinishReasonAndNonTextContentAreRejected() throws {
        for json in [
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"provider-private-payload"}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":42},"finish_reason":null}]}"#
        ] {
            XCTAssertThrowsError(try decode(json))
        }
    }

    func testIncompleteResponsesUseOnlyRecognizedReasons() throws {
        for (reason, key): (String, L10n.Key) in [
            ("max_output_tokens", .apiOutputLimit), ("content_filter", .apiContentFiltered),
            ("private-provider-reason", .apiIncomplete)
        ] {
            let response = """
            {"status":"incomplete","incomplete_details":{"reason":"\(reason)"},"output":[
              {"type":"message","content":[{"type":"output_text","text":"partial"}]}]}
            """
            let event = #"{"type":"response.incomplete","response":\#(response)}"#
            XCTAssertEqual(try decode(event, mode: .responses), [.failed(AppError(key))])
            XCTAssertEqual(try ProtocolStreamDecoder.events(fromJSON: Data(response.utf8), mode: .responses),
                           [.delta("partial"), .failed(AppError(key))])
        }
        let empty = #"{"status":"incomplete","incomplete_details":{"reason":"content_filter"},"output":[]}"#
        XCTAssertEqual(try ProtocolStreamDecoder.events(fromJSON: Data(empty.utf8), mode: .responses),
                       [.failed(AppError(.apiContentFiltered))])
    }

    func testResponsesDecodeOnlyFieldsRelevantToThisEvent() throws {
        XCTAssertEqual(try decode(#"{"type":"response.reasoning.delta","delta":{"other":42}}"#, mode: .responses), [])
        XCTAssertEqual(try decode(#"{"type":"response.completed","response":{"error":null}}"#, mode: .responses), [.completed])
        for body in ["null", #"{"status":1}"#, #"{"status":"incomplete"}"#, #"{"error":{"message":"private"}}"#] {
            XCTAssertThrowsError(try decode(#"{"type":"response.completed","response":\#(body)}"#, mode: .responses))
        }
    }

    func testChatProviderErrorTakesPrecedenceOverChoices() {
        XCTAssertThrowsError(try decode(#"{"error":{"type":"api_error","message":"private"},"choices":[]}"#))
    }

    func testResponsesErrorCannotCompleteOrReportUsage() {
        let json = #"{"type":"response.completed","error":{"code":"model_not_found"},"response":{"status":"completed","usage":{"input_tokens":9}}}"#
        let event = SSEEvent(name: "message", data: Data(json.utf8))
        XCTAssertThrowsError(try ProtocolStreamDecoder.events(from: event, mode: .responses) { _ in
            XCTFail("A provider error must not count as successful usage")
        })
    }

    func testMissingResponseFieldsAreProtocolErrorsNotOutputLimits() {
        for body in [#"{"status":"completed"}"#, #"{"output":[]}"#] {
            XCTAssertThrowsError(try ProtocolStreamDecoder.events(fromJSON: Data(body.utf8), mode: .responses)) {
                XCTAssertTrue($0 is SSETransportFailure || $0 is DecodingError)
            }
        }
        XCTAssertThrowsError(try decode(#"{"type":"response.completed"}"#, mode: .responses)) {
            XCTAssertTrue($0 is SSETransportFailure || $0 is DecodingError)
        }
    }

    func testFailedResponseClassifiesProviderCodeWhileKeepingPartialText() throws {
        let body = """
        {"status":"failed","error":{"code":"insufficient_quota","message":"private"},
         "output":[{"type":"message","content":[{"type":"output_text","text":"partial"}]}]}
        """
        XCTAssertEqual(try ProtocolStreamDecoder.events(fromJSON: Data(body.utf8), mode: .responses),
                       [.delta("partial"), .failed(AppError(.apiRateLimit))])
    }

    func testInBandErrorsKeepOnlyRecognizedCodesAcrossBothProtocols() {
        let envelope = #"{"error":{"code":"private","type":"authentication_error","message":"private"}}"#
        for mode in APIMode.allCases {
            XCTAssertThrowsError(try decode(envelope, mode: mode)) { error in
                XCTAssertEqual((error as? ProviderFailure)?.key, .apiKeyInvalid)
                XCTAssertFalse(String(describing: error).contains("private"))
            }
            XCTAssertThrowsError(try ProtocolStreamDecoder.events(fromJSON: Data(envelope.utf8), mode: mode)) {
                XCTAssertEqual(($0 as? ProviderFailure)?.key, .apiKeyInvalid)
            }
        }
        for event in [#"{"type":"error","code":"model_not_found"}"#,
                      #"{"type":"response.failed","response":{"error":{"code":"model_not_found"}}}"#] {
            XCTAssertThrowsError(try decode(event, mode: .responses)) {
                XCTAssertEqual(($0 as? ProviderFailure)?.key, .apiModelUnavailable)
            }
        }
    }

    func testEmptyKeepalivesAndDoneAreNeverSuccessfulTerminals() throws {
        for mode in APIMode.allCases {
            XCTAssertEqual(try decode("", mode: mode), [])
            XCTAssertEqual(try decode("  [DONE]\r\n", mode: mode), [])
            XCTAssertEqual(try decode("[DONE]", mode: mode), [])
        }
    }
}
