import XCTest
import BigBangCore
import BigBangTestSupport
@testable import BigBangNetworking

@MainActor final class SharedRequestTests: XCTestCase {
    private func makeRequest(_ server: SSEFixture, text: String = "transport-waiting-headers",
                             mode: ResultCacheMode = .shared, key: String = "fixture") -> ModelRequest {
        var config = Configuration(language: .english)
        config.apiBaseURL = server.baseURL
        config.apiMode = .chatCompletions
        config.resultCache = mode
        config.streaming = text != "transport-json"
        return ModelRequest(text: text, instructions: "Translate", configuration: config, apiKey: key)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    func testLastSubscriberClosesConnectionAndResetSeparatesRequests() async throws {
        let server = try SSEFixture(); defer { server.stop() }
        let cache = ModelCache(), a = UUID(), b = UUID(), c = UUID()
        let suite = "BigBangTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        cache.enableStatisticsPersistence(in: defaults)
        let request = makeRequest(server)
        for id in [a, b] {
            XCTAssertNil(try cache.start(request, note: id) { _ in XCTFail("Cancelled") })
        }
        try await eventually { server.recordedRequests.count == 1 }
        XCTAssertEqual(cache.statistics.coalescedRequests, 1)
        let restored = ModelCache()
        restored.enableStatisticsPersistence(in: defaults)
        XCTAssertEqual(restored.statistics.coalescedRequests, 1)
        cache.close(note: a)
        cache.reset()
        XCTAssertNil(try cache.start(request, note: c) { _ in XCTFail("Cancelled") })
        try await eventually { server.recordedRequests.count == 2 }
        XCTAssertTrue(server.recordedPeerDisconnections.isEmpty)
        cache.cancel(note: b)
        try await eventually { server.recordedPeerDisconnections.count == 1 }
        cache.close(note: c)
        try await eventually { server.recordedPeerDisconnections.count == 2 }
        XCTAssertEqual(cache.statistics.coalescedRequests, 0)
        XCTAssertEqual(cache.statistics.completedRequests, 0)
    }

    func testIsolationAndRetryStartsFresh() async throws {
        let server = try SSEFixture(); defer { server.stop() }
        let cache = ModelCache()
        var notes = [UUID]()
        for mode in [ResultCacheMode.off, .note, .shared] {
            for i in 0..<2 {
                let id = UUID()
                notes.append(id)
                XCTAssertNil(try cache.start(makeRequest(server, mode: mode), note: id,
                                             refresh: mode == .shared && i == 1) { _ in XCTFail("Cancelled") })
            }
        }
        let other = UUID()
        XCTAssertNil(try cache.start(makeRequest(server, key: "different"), note: other) { _ in XCTFail("Cancelled") })
        try await eventually { server.recordedRequests.count == 7 }
        XCTAssertEqual(cache.statistics.coalescedRequests, 0)
        for id in notes + [other] { cache.close(note: id) }
    }

    func testFailureReachesBothNotesAndNextRequestStartsFresh() async throws {
        let server = try SSEFixture(); defer { server.stop() }
        let cache = ModelCache(), a = UUID(), b = UUID()
        let request = makeRequest(server, text: "incomplete")
        var left = [StreamEvent](), right = [StreamEvent]()
        XCTAssertNil(try cache.start(request, note: a) { left.append($0) })
        try await eventually { left.count == 1 }
        XCTAssertNil(try cache.start(request, note: b) { right.append($0) })
        XCTAssertEqual(right, [.delta("部分结果")])
        try await eventually { left.count == 2 && right.count == 2 }
        XCTAssertEqual(left, right)
        guard case .failed = right.last else { return XCTFail("Expected failure") }
        XCTAssertEqual(server.recordedRequests.count, 1)
        XCTAssertEqual(cache.statistics.completedRequests, 0)
        XCTAssertNil(try cache.start(request, note: a) { _ in })
        try await eventually { server.recordedRequests.count == 2 }
        cache.cancel(note: a)
    }

    func testRestartInsideFailureCallbackDoesNotJoinFinishedRequest() async throws {
        let server = try SSEFixture(); defer { server.stop() }
        let cache = ModelCache(), replacement = UUID()
        let request = makeRequest(server, text: "truncated")
        var failures = 0
        for _ in 0..<2 {
            XCTAssertNil(try cache.start(request, note: UUID()) { event in
                guard case .failed = event else { return }
                failures += 1
                if failures == 1 {
                    do {
                        _ = try cache.start(request, note: replacement) { update in
                            if case .failed = update { failures += 1 }
                        }
                    } catch { XCTFail("Unexpected validation failure") }
                }
            })
        }
        try await eventually { failures == 3 }
        XCTAssertEqual(server.recordedRequests.count, 2)
        XCTAssertEqual(cache.statistics.coalescedRequests, 1)
    }

    func testNonStreamingSubscribersAndCompletedHit() async throws {
        let server = try SSEFixture(); defer { server.stop() }
        let cache = ModelCache()
        let request = makeRequest(server, text: "transport-json")
        var events = [StreamEvent]()
        for _ in 0..<2 {
            XCTAssertNil(try cache.start(request, note: UUID()) { events.append($0) })
        }
        try await eventually { events.count == 4 }
        XCTAssertEqual(events, [.delta("你好 🌍"), .delta("你好 🌍"), .completed, .completed])
        XCTAssertEqual(try cache.start(request, note: UUID()) { _ in XCTFail("Local hit") }, "你好 🌍")
        XCTAssertEqual(server.recordedRequests.count, 1)
        XCTAssertEqual(cache.statistics.completedRequests, 1)
        XCTAssertEqual(cache.statistics.coalescedRequests, 1)
        XCTAssertEqual(cache.statistics.localHits, 1)
    }
}
