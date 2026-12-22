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

    func testChatRoleAndUsageEventsCarryNoTextOrCompletion() throws {
        XCTAssertEqual(try decode("""
        {"choices":[{"index":0,"delta":{"role":"assistant"},"finish_reason":null}]}
        """), [])
        XCTAssertEqual(try decode("""
        {"choices":[],"usage":{"input_tokens":7,"provider_extension":true}}
        """), [])
    }

    func testChatOutputLimitPreservesTextInTheTerminalChunk() throws {
        let events = try decode("""
        {"choices":[{"index":0,"delta":{"content":"partial result"},"finish_reason":"length"}]}
        """)
        XCTAssertEqual(events.first, .delta("partial result"))
        XCTAssertEqual(events.count, 2)
        guard case .failed(let failure) = events.last else { return XCTFail("Output limit must fail") }
        let message = failure.message(language: .english)
        XCTAssertEqual(message, "The response did not finish normally (length). Partial output has been kept.")
    }

    func testUnknownFinishReasonAndNonTextContentAreRejected() throws {
        for json in [
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"provider-private-payload"}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":42},"finish_reason":null}]}"#
        ] {
            XCTAssertThrowsError(try decode(json))
        }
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

    func testEmptyKeepalivesAndDoneAreNeverSuccessfulTerminals() throws {
        for mode in APIMode.allCases {
            XCTAssertEqual(try decode("", mode: mode), [])
            XCTAssertEqual(try decode("  [DONE]\r\n", mode: mode), [])
            XCTAssertEqual(try decode("[DONE]", mode: mode), [])
        }
    }
}
