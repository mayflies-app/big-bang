import XCTest
import BigBangCore
import BigBangTestSupport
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

    func testCleanedBytesAndGenerationSettings() async throws {
        let cache = ModelCache(), id = UUID()
        cache.complete(try cache.begin(request("é"), note: id), output: "ok")
        for same in ["é ", "\r\n\u{FEFF}é\u{200B} \n"] {
            XCTAssertEqual(try cache.begin(request(same), note: id).result, "ok")
        }
        for other in [request("e\u{301}"), request("é", prompt: "Other"),
                      request("é", key: "changed"), request("é") { $0.model = "other" },
                      request("é") { $0.apiBaseURL = "https://example.org" },
                      request("é") { $0.apiMode = .chatCompletions },
                      request("é") { $0.reasoningEffort = .high }, request("é") { $0.streaming = false }] {
            XCTAssertNil(try cache.begin(other, note: id).result)
        }
        XCTAssertEqual(try cache.begin(request("é"), note: id).result, "ok")
        cache.complete(try cache.begin(request("\tB\tC\n1\t2\t"), note: id), output: "three columns")
        XCTAssertNil(try cache.begin(request("B\tC\n1\t2"), note: id).result)
    }

    func testSharedPrefixesDoNotMixTasksQuestionsOrEffectiveModels() async throws {
        let cache = ModelCache()
        var config = Configuration(language: .english)
        config.resultCache = .shared
        config.sharedDocumentPrefix = true
        config.model = "gpt-5.6"
        let source = String(repeating: "材料 🌐 ", count: 512)
        func lookup(_ preset: Preset, _ input: FollowUpInput? = nil) throws -> ModelCache.Lookup {
            let request = ModelRequest(text: input?.text ?? source, preset: preset, configuration: config,
                                       apiKey: "fixture", followUp: input)
            return try cache.begin(request, note: UUID())
        }
        var tasks = Array(config.presets.prefix(3))
        tasks[0].modelOverride = config.model
        for preset in tasks {
            let lookup = try lookup(preset)
            XCTAssertNil(lookup.result)
            cache.complete(lookup, output: preset.name)
        }
        for preset in tasks.reversed() { XCTAssertEqual(try lookup(preset).result, preset.name) }
        let follow = try FollowUpInput(context: .source, question: "Why?", source: source,
                                       result: "", language: config.language)
        let first = try lookup(follow.preset, follow)
        XCTAssertNil(first.result)
        cache.complete(first, output: "because")
        XCTAssertNil(try lookup(follow.preset, follow.replacingQuestion(with: "When?")).result)
        XCTAssertEqual(try lookup(follow.preset, follow).result, "because")
        let original = config
        config.model = "other"
        cache.configurationDidChange(from: original, to: config)
        XCTAssertEqual(try lookup(tasks[0]).result, tasks[0].name)
        XCTAssertNil(try lookup(tasks[1]).result)
        let other = config
        config = original
        cache.configurationDidChange(from: other, to: config)
        XCTAssertEqual(try lookup(tasks[1]).result, tasks[1].name)
        config.apiBaseURL += "/"
        cache.configurationDidChange(from: original, to: config)
        XCTAssertEqual(try lookup(tasks[0]).result, tasks[0].name)
        config.apiBaseURL = "https://gateway.example/v1"
        cache.configurationDidChange(from: original, to: config)
        config = original
        XCTAssertNil(try lookup(tasks[0]).result)
    }

    func testFollowUpResultReuseRequiresTheEntireOrderedBranch() async throws {
        let root = try FollowUpInput(context: .selection, question: "Root?", source: "omit", result: "omit",
                                     selection: "Only this", language: .english)
        for mode in APIMode.allCases {
            let cache = ModelCache()
            var config = Configuration(language: .english)
            config.resultCache = .shared
            config.apiMode = mode
            func lookup(_ input: FollowUpInput, authenticated: Bool = true) throws -> String? {
                let request = ModelRequest(text: input.text, preset: input.preset, configuration: config,
                                           apiKey: "fixture", followUp: authenticated ? input : nil)
                let found = try cache.begin(request, note: UUID())
                if found.result == nil { cache.complete(found, output: "answer " + String(cache.statistics.completedRequests)) }
                return found.result
            }
            let left = try root.continuing(question: "Why?", answer: "A", language: .english)
            let right = try root.continuing(question: "Why?", answer: "B", language: .english)
            XCTAssertNil(try lookup(left))
            XCTAssertNil(try lookup(right))
            XCTAssertNil(try lookup(left, authenticated: false))
            let otherRoot = try root.replacingQuestion(with: "Other root?")
            XCTAssertNil(try lookup(otherRoot.continuing(question: "Why?", answer: "A", language: .english)))
            let child = try left.continuing(question: "More?", answer: "Only left", language: .english)
            let repeated = try child.branching(after: 1, question: "Why?", language: .english)
            XCTAssertNotEqual(repeated.preset.id, left.preset.id)
            XCTAssertEqual(try lookup(repeated), "answer 0")
            XCTAssertEqual(try lookup(right), "answer 1")
            XCTAssertEqual(cache.statistics.completedRequests, 4)
            XCTAssertEqual(cache.statistics.localHits, 2)
        }
    }

    func testUnchangedGenerationReusesResultsAcrossPresentationAndUnusedOptions() async throws {
        let cache = ModelCache(), note = UUID()
        var config = Configuration(language: .english)
        config.apiMode = .chatCompletions
        config.apiBaseURL = "https://example.org/v1"
        config.thinking = .disabled
        func lookup() throws -> ModelCache.Lookup {
            let request = ModelRequest(text: "text", instructions: "Fixed task", configuration: config, apiKey: "fixture")
            return try cache.begin(request, note: note)
        }
        cache.complete(try lookup(), output: "answer")
        config.language = .simplifiedChinese
        XCTAssertEqual(try lookup().result, "answer")
        config.apiBaseURL += "/"
        config.model = " " + config.model + "\n"
        config.includeStreamUsage = true
        config.reasoningEffort = .high
        XCTAssertEqual(try lookup().result, "answer")
        config.thinking = .enabled
        XCTAssertNil(try lookup().result)
        config.thinking = .disabled
        config.apiBaseURL = "https://example.org/V1"
        XCTAssertNil(try lookup().result)
    }

    func testFailedRefreshJoinsReadersAndPreservesOnlyTheOriginalLifetime() async throws {
        let server = try SSEFixture(paceForInteraction: false); defer { server.stop() }
        var now = ContinuousClock.now
        let cache = ModelCache(now: { now })
        let input = request("incomplete") { $0.apiBaseURL = server.baseURL; $0.resultCache = .shared }
        cache.complete(try cache.begin(input, note: UUID()), output: "last good")
        now += .seconds(590)
        let failed = expectation(description: "Both notes see the refresh fail")
        failed.expectedFulfillmentCount = 2
        var received = [[StreamEvent]](repeating: [], count: 2)
        for index in received.indices {
            XCTAssertNil(try cache.start(input, note: UUID(), refresh: index == 0) { event in
                received[index].append(event)
                if case .failed = event { failed.fulfill() }
            })
        }
        await fulfillment(of: [failed], timeout: 4)
        XCTAssertEqual(received[0], received[1])
        XCTAssertEqual(received[0].first, .delta("部分结果"))
        XCTAssertEqual(server.recordedRequests.count, 1)
        XCTAssertEqual(cache.statistics.completedRequests, 1)
        XCTAssertEqual(cache.statistics.coalescedRequests, 1)
        XCTAssertEqual(cache.statistics.localHits, 0)
        XCTAssertEqual(try cache.begin(input, note: UUID()).result, "last good")
        now += .seconds(10)
        XCTAssertNil(try cache.begin(input, note: UUID()).result)
    }

    func testCancelledRefreshRespectsScopeAndCannotResurrectEvictedEntries() async throws {
        let server = try SSEFixture(); defer { server.stop() }
        for mode in [ResultCacheMode.note, .shared] {
            let cache = ModelCache(capacity: 1), id = UUID()
            let input = request("transport-waiting-headers") { $0.apiBaseURL = server.baseURL; $0.resultCache = mode }
            cache.complete(try cache.begin(input, note: id), output: "good")
            XCTAssertNil(try cache.start(input, note: id, refresh: true) { _ in XCTFail("Cancelled") })
            if mode == .shared { cache.close(note: id) } else { cache.cancel(note: id) }
            let next = mode == .shared ? UUID() : id
            XCTAssertEqual(try cache.begin(input, note: next).result, "good")
            XCTAssertNil(try cache.start(input, note: next, refresh: true) { _ in XCTFail("Cancelled") })
            cache.complete(try cache.begin(request("other"), note: UUID()), output: "new")
            cache.cancel(note: next)
            XCTAssertNil(try cache.begin(input, note: next).result)
        }
    }

    func testSuccessfulRefreshRetiresPreviousResultEvenWhenTooLargeToCache() async throws {
        let server = try SSEFixture(paceForInteraction: false); defer { server.stop() }
        let input = request("success") { $0.apiBaseURL = server.baseURL; $0.resultCache = .shared }
        for limit in [3, 1024] {
            let cache = ModelCache(byteLimit: limit)
            cache.complete(try cache.begin(input, note: UUID()), output: "old")
            let complete = expectation(description: "New result delivered to both notes")
            complete.expectedFulfillmentCount = 2
            for refresh in [true, false] {
                XCTAssertNil(try cache.start(input, note: UUID(), refresh: refresh) { event in
                    if event == .completed { complete.fulfill() }
                })
            }
            await fulfillment(of: [complete], timeout: 4)
            XCTAssertEqual(cache.statistics.coalescedRequests, 1)
            XCTAssertEqual(cache.statistics.completedRequests, 2)
            XCTAssertEqual(try cache.begin(input, note: UUID()).result, limit == 3 ? nil : "你好 🌍\n流式完成")
        }
        XCTAssertEqual(server.recordedRequests.count, 2)
    }

    func testSupersededRefreshDeliversToItsReaderWithoutReplacingLastGoodAnswer() async throws {
        let server = try SSEFixture(paceForInteraction: false); defer { server.stop() }
        let cache = ModelCache(), newer = UUID()
        let input = request("success") { $0.apiBaseURL = server.baseURL; $0.resultCache = .shared }
        cache.complete(try cache.begin(input, note: UUID()), output: "old")
        let complete = expectation(description: "Original reader completes independently")
        XCTAssertNil(try cache.start(input, note: UUID(), refresh: true) { event in
            if event == .completed { complete.fulfill() }
        })
        XCTAssertNil(try cache.start(input, note: newer, refresh: true) { _ in XCTFail("Cancelled") })
        cache.cancel(note: newer)
        await fulfillment(of: [complete], timeout: 4)
        XCTAssertEqual(try cache.begin(input, note: UUID()).result, "old")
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
