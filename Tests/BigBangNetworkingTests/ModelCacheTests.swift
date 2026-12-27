import XCTest
import BigBangCore
@testable import BigBangNetworking

@MainActor final class ModelCacheTests: XCTestCase {
    private func request(_ text: String = "source", prompt: String = "Translate", key: String = "test",
                         configure: (inout Configuration) -> Void = { _ in }) -> ModelRequest {
        var config = Configuration(language: .english)
        configure(&config)
        return ModelRequest(text: text, instructions: prompt, configuration: config, apiKey: key)
    }

    func testStatisticsPersistAcrossLaunchesWithoutResultsAndResetDiscardsLateWork() async throws {
        let suite = "BigBangTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = ContinuousClock.now
        let note = UUID()
        let cache = ModelCache(now: { now })
        cache.enableStatisticsPersistence(in: defaults)
        let first = try cache.begin(request(), note: note)
        now += .milliseconds(100)
        cache.complete(first, output: "answer", usage: .init(inputTokens: 100, cachedTokens: 80, outputTokens: 7),
                       firstText: now - .milliseconds(60))
        XCTAssertEqual(try cache.begin(request(), note: note).result, "answer")

        let restored = ModelCache(now: { now })
        restored.enableStatisticsPersistence(in: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(restored.statistics.localHits, 1)
        XCTAssertEqual(restored.statistics.outputTokens, 7)
        XCTAssertEqual(restored.statistics.cachedTokens, 80)
        XCTAssertEqual(restored.sessionStatistics.localHits, 0)
        XCTAssertEqual(restored.sessionStatistics.completedRequests, 0)
        XCTAssertNil(restored.sessionStatistics.hitRate)
        let next = try restored.begin(request(), note: note)
        XCTAssertNil(next.result)
        restored.invalidate()
        now += .milliseconds(300)
        restored.complete(next, output: "new", usage: .init(inputTokens: 300, cachedTokens: 0, outputTokens: nil),
                          firstText: now - .milliseconds(220))
        XCTAssertEqual(restored.statistics.completedRequests, 2)
        XCTAssertEqual(restored.statistics.inputTokens, 400)
        XCTAssertEqual(restored.statistics.hitRate, 0.2)
        XCTAssertEqual(restored.statistics.averageFirstTextMS, 60)
        XCTAssertEqual(restored.statistics.averageDurationMS, 200)
        XCTAssertEqual(restored.sessionStatistics.completedRequests, 1)
        XCTAssertEqual(restored.sessionStatistics.averageDurationMS, 300)
        XCTAssertEqual(restored.sessionStatistics.measuredInput, 300)
        XCTAssertEqual(restored.sessionStatistics.hitRate, 0)

        let domain = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertEqual(domain.count, 1)
        let data = try XCTUnwrap(domain.values.first as? Data)
        XCTAssertNoThrow(try JSONDecoder().decode([String: Int].self, from: data))
        let pending = try restored.begin(request(), note: note, refresh: true)
        restored.reset()
        restored.complete(pending, output: "late")
        XCTAssertEqual(restored.sessionStatistics.completedRequests, 0)
        XCTAssertNil(restored.sessionStatistics.hitRate)
        let afterReset = ModelCache()
        afterReset.enableStatisticsPersistence(in: defaults)
        XCTAssertEqual(afterReset.statistics.completedRequests, 0)
        XCTAssertEqual(afterReset.statistics.localHits, 0)
        XCTAssertNil(afterReset.statistics.inputTokens)
        XCTAssertNil(afterReset.statistics.hitRate)
    }

    func testInvalidSavedStatisticsAreIgnoredAndReplacedOnSuccess() async throws {
        let suite = "BigBangTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = ModelCache()
        cache.enableStatisticsPersistence(in: defaults)
        cache.complete(try cache.begin(request(), note: UUID()), output: "one")
        let domain = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        let key = try XCTUnwrap(domain.keys.first)
        let data = try XCTUnwrap(defaults.data(forKey: key))
        var values = try JSONDecoder().decode([String: Int].self, from: data)
        var unpaired = values
        unpaired["inputTokens"] = 100
        unpaired["measuredInput"] = 100
        values["completedRequests"] = Int.max
        for invalid in [Data(), try JSONEncoder().encode(values), try JSONEncoder().encode(unpaired)] {
            defaults.set(invalid, forKey: key)
            let restored = ModelCache()
            restored.enableStatisticsPersistence(in: defaults)
            XCTAssertEqual(restored.statistics.completedRequests, 0)
            restored.complete(try restored.begin(request(), note: UUID()), output: "two")
            let next = ModelCache()
            next.enableStatisticsPersistence(in: defaults)
            XCTAssertEqual(next.statistics.completedRequests, 1)
            XCTAssertNil(next.statistics.inputTokens)
        }
    }

    func testScopeRefreshAndValidation() async throws {
        let cache = ModelCache(), a = UUID(), b = UUID()
        let first = try cache.begin(request(), note: a)
        cache.complete(first, output: "one")
        XCTAssertEqual(try cache.begin(request(), note: a).result, "one")
        XCTAssertNil(try cache.begin(request(), note: b).result)
        let retry = try cache.begin(request(), note: a, refresh: true)
        XCTAssertNil(retry.result)
        cache.complete(retry, output: "two")
        XCTAssertEqual(try cache.begin(request(), note: a).result, "two")
        cache.close(note: a)
        XCTAssertNil(try cache.begin(request(), note: a).result)
        let shared = request { $0.resultCache = .shared }
        cache.complete(try cache.begin(shared, note: a), output: "shared")
        cache.close(note: a)
        XCTAssertEqual(try cache.begin(shared, note: b).result, "shared")
        let off = request { $0.resultCache = .off }
        cache.complete(try cache.begin(off, note: a), output: "disabled")
        XCTAssertNil(try cache.begin(off, note: a).result)
        XCTAssertThrowsError(try cache.begin(request(key: ""), note: a))
        XCTAssertThrowsError(try cache.begin(request("  "), note: a))
    }

    func testExactBytesAndGenerationSettings() async throws {
        let cache = ModelCache(), id = UUID()
        cache.complete(try cache.begin(request("é"), note: id), output: "ok")
        for other in [request("e\u{301}"), request("é "), request("é", prompt: "Other"),
                      request("é", key: "changed"), request("é") { $0.model = "other" },
                      request("é") { $0.apiBaseURL = "https://example.org" },
                      request("é") { $0.apiMode = .chatCompletions },
                      request("é") { $0.reasoningEffort = .high }, request("é") { $0.streaming = false }] {
            XCTAssertNil(try cache.begin(other, note: id).result)
        }
        XCTAssertEqual(try cache.begin(request("é"), note: id).result, "ok")
    }

    func testLimitsExpiryAndInvalidationWhileRunning() async throws {
        var now = ContinuousClock.now
        let cache = ModelCache(capacity: 2, byteLimit: 8, now: { now })
        let id = UUID()
        for text in ["a", "b"] { cache.complete(try cache.begin(request(text), note: id), output: text) }
        XCTAssertNotNil(try cache.begin(request("a"), note: id).result)
        cache.complete(try cache.begin(request("c"), note: id), output: "c")
        XCTAssertNil(try cache.begin(request("b"), note: id).result)
        cache.complete(try cache.begin(request("d"), note: id), output: "🌍🌍")
        XCTAssertNil(try cache.begin(request("a"), note: id).result)
        XCTAssertNil(try cache.begin(request("c"), note: id).result)
        now += .seconds(601)
        XCTAssertNil(try cache.begin(request("d"), note: id).result)
        let pending = try cache.begin(request(), note: id)
        cache.reset()
        cache.complete(pending, output: "late")
        XCTAssertNil(try cache.begin(request(), note: id).result)
        XCTAssertEqual(cache.statistics.completedRequests, 0)
    }

    func testLateCompletionCannotReplaceNewerSharedAnswer() async throws {
        var now = ContinuousClock.now
        let cache = ModelCache(now: { now })
        let shared = request { $0.resultCache = .shared }
        let old = try cache.begin(shared, note: UUID())
        now += .milliseconds(50)
        let fresh = try cache.begin(shared, note: UUID(), refresh: true)
        now += .milliseconds(100)
        cache.complete(fresh, output: "fresh", firstText: now)
        now += .milliseconds(50)
        cache.complete(old, output: "old")
        XCTAssertEqual(try cache.begin(shared, note: UUID()).result, "fresh")
        XCTAssertEqual(cache.statistics.averageDurationMS, 150)
        XCTAssertEqual(cache.statistics.averageFirstTextMS, 100)
        let pending = try cache.begin(shared, note: UUID(), refresh: true)
        cache.invalidate()
        cache.complete(pending, output: "after change")
        XCTAssertNil(try cache.begin(shared, note: UUID()).result)
        XCTAssertEqual(cache.statistics.completedRequests, 3)
    }

    func testWeightedRatesIgnoreMissingMetadataAndLocalResults() async throws {
        let cache = ModelCache(), id = UUID()
        for usage in [ModelUsage(inputTokens: 10, cachedTokens: 0, outputTokens: 4),
                      ModelUsage(inputTokens: 90, cachedTokens: 80, outputTokens: 6),
                      ModelUsage(inputTokens: 100, cachedTokens: nil, outputTokens: nil), nil] {
            cache.complete(try cache.begin(request(), note: id, refresh: true), output: "x", usage: usage)
        }
        XCTAssertEqual(try cache.begin(request(), note: id).result, "x")
        XCTAssertEqual(cache.statistics.localHits, 1)
        XCTAssertEqual(cache.statistics.completedRequests, 4)
        XCTAssertEqual(cache.statistics.inputTokens, 200)
        XCTAssertEqual(cache.statistics.outputTokens, 10)
        XCTAssertEqual(cache.statistics.cachedTokens, 80)
        XCTAssertEqual(cache.statistics.measuredInput, 100)
        XCTAssertEqual(cache.statistics.hitRate, 0.8)
        XCTAssertEqual(cache.sessionStatistics.localHits, 1)
        XCTAssertEqual(cache.sessionStatistics.hitRate, 0.8)
    }
}
