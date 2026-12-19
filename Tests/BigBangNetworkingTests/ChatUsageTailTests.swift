import XCTest
import BigBangCore
import BigBangNetworking
import BigBangTestSupport

@MainActor final class ChatUsageTailTests: XCTestCase {
    private func request(_ fixture: SSEFixture, _ scenario: String, enabled: Bool = true) -> ModelRequest {
        var config = Configuration(language: .english)
        config.apiBaseURL = fixture.baseURL
        config.apiMode = .chatCompletions
        config.includeStreamUsage = enabled
        return ModelRequest(text: "transport-usage-" + scenario, instructions: "Translate",
                            configuration: config, apiKey: "fixture")
    }

    func testOptionalUsageTailNeverReplacesStop() async throws {
        let fixture = try SSEFixture(); defer { fixture.stop() }
        for scenario in ["separate", "done", "eof", "held", "malformed", "no-stop", "disabled"] {
            let stream = ModelStream()
            var samples = [ModelUsage]()
            var events = [StreamEvent]()
            let end = expectation(description: scenario)
            try stream.start(request(fixture, scenario, enabled: scenario != "disabled"),
                             onUsage: { samples.append($0) }) { event in
                events.append(event)
                if case .delta = event { return }
                if scenario == "separate" {
                    XCTAssertEqual(samples, [.init(inputTokens: 200, cachedTokens: 120, outputTokens: 5)])
                } else { XCTAssertTrue(samples.isEmpty, scenario) }
                end.fulfill()
            }
            await fulfillment(of: [end], timeout: 3)
            XCTAssertEqual(events.count, 2, scenario)
            XCTAssertEqual(events.first, .delta("answer"))
            if scenario == "no-stop" {
                guard case .failed = events.last else { return XCTFail("Usage is not completion") }
            } else { XCTAssertEqual(events.last, .completed, scenario) }
            stream.cancel()
        }
    }

    func testCancellationDuringUsageWaitSuppressesCompletionAndTimer() async throws {
        let fixture = try SSEFixture(); defer { fixture.stop() }
        let stream = ModelStream()
        let started = expectation(description: "last text")
        var events = [StreamEvent]()
        try stream.start(request(fixture, "held"), onUsage: { _ in XCTFail("unexpected usage") }) { event in
            events.append(event)
            if case .delta = event { started.fulfill() }
        }
        await fulfillment(of: [started], timeout: 3)
        try await Task.sleep(for: .milliseconds(30))
        stream.cancel()
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertEqual(events, [.delta("answer")])
    }
}
