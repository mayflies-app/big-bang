import BigBangCore
import Combine
import CryptoKit
import Foundation

public struct CacheStatistics: Codable {
    public fileprivate(set) var localHits = 0
    public fileprivate(set) var coalescedRequests = 0
    public fileprivate(set) var completedRequests = 0
    public private(set) var inputTokens: Int?
    public private(set) var outputTokens: Int?
    public private(set) var cachedTokens: Int?
    public private(set) var measuredInput = 0
    private var firstText = 0
    private var firstTextCount = 0
    private var duration = 0

    fileprivate var isValid: Bool {
        // Leave room for increments even if the preferences were edited externally.
        let counters = [localHits, coalescedRequests, completedRequests, firstTextCount, firstText, duration]
        return counters.allSatisfy { (0...Int.max / 2).contains($0) } &&
            firstTextCount <= completedRequests && firstText <= duration &&
            (outputTokens ?? 0) >= 0 && (cachedTokens ?? 0) >= 0 &&
            (measuredInput == 0 || cachedTokens != nil) &&
            (cachedTokens ?? 0) <= measuredInput && measuredInput <= (inputTokens ?? 0)
    }

    public var hitRate: Double? {
        guard let cachedTokens, measuredInput > 0 else { return nil }
        return Double(cachedTokens) / Double(measuredInput)
    }
    public var averageFirstTextMS: Int? { firstTextCount > 0 ? firstText / firstTextCount : nil }
    public var averageDurationMS: Int? { completedRequests > 0 ? duration / completedRequests : nil }

    fileprivate mutating func record(usage: ModelUsage?, first: Duration?, elapsed: Duration) {
        func milliseconds(_ d: Duration) -> Int {
            Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
        }
        completedRequests += 1
        duration += milliseconds(elapsed)
        if let first {
            firstTextCount += 1
            firstText += milliseconds(first)
        }
        // Optional provider data is untrusted. Keep the numerator and denominator paired.
        guard let usage, (0...Int.max - (inputTokens ?? 0)).contains(usage.inputTokens) else { return }
        inputTokens = (inputTokens ?? 0) + usage.inputTokens
        if let output = usage.outputTokens, (0...Int.max - (outputTokens ?? 0)).contains(output) {
            outputTokens = (outputTokens ?? 0) + output
        }
        if let cached = usage.cachedTokens, (0...usage.inputTokens).contains(cached) {
            cachedTokens = (cachedTokens ?? 0) + cached
            measuredInput += usage.inputTokens
        }
    }
}

/// Active notes share a transport only in All Notes mode. Completed entries are least recently used first.
@MainActor public final class ModelCache: ObservableObject {
    public static let shared = ModelCache()
    private static let statisticsKey = "usageStatistics.v1"
    private var statisticsDefaults: UserDefaults?
    /// Both periods update together. Only the cumulative counters go into preferences.
    public private(set) var sessionStatistics = CacheStatistics()
    @Published public private(set) var statistics = CacheStatistics() {
        didSet {
            guard let defaults = statisticsDefaults else { return }
            if statistics.completedRequests == 0 && statistics.localHits == 0 && statistics.coalescedRequests == 0 {
                defaults.removeObject(forKey: Self.statisticsKey)
            } else if let data = try? JSONEncoder().encode(statistics) {
                defaults.set(data, forKey: Self.statisticsKey)
            }
        }
    }

    private func record(_ change: (inout CacheStatistics) -> Void) {
        change(&sessionStatistics)
        change(&statistics)
    }

    /// Only normal launches use standard defaults. Native checks may seed a disposable suite.
    public func enableStatisticsPersistence(in defaults: UserDefaults) {
        guard statisticsDefaults == nil else { return }
        if let data = defaults.data(forKey: Self.statisticsKey),
           let saved = try? JSONDecoder().decode(CacheStatistics.self, from: data), saved.isValid {
            statistics = saved
        }
        statisticsDefaults = defaults
    }

    fileprivate struct Key: Equatable {
        let note: UUID?
        let digest: SHA256.Digest
    }
    struct Lookup {
        public let result: String?
        fileprivate var key: Key?
        fileprivate let generation: UUID
        fileprivate let statisticsSession: UUID
        fileprivate let start: ContinuousClock.Instant
    }
    private struct Entry {
        let key: Key
        let output: String
        let started: ContinuousClock.Instant
        let expires: ContinuousClock.Instant
    }
    @MainActor private final class Pending {
        private(set) var lookup: Lookup
        let stream = ModelStream()
        var receivers: [UUID: @MainActor (StreamEvent) -> Void] = [:]
        var usage: ModelUsage?
        var firstText: ContinuousClock.Instant?
        // nil disables both late joins and storage, while existing notes keep streaming.
        var replay: String?

        init(_ lookup: Lookup) {
            self.lookup = lookup
            replay = lookup.key == nil ? nil : ""
        }

        /// Retired requests keep delivering to their readers, but cannot replace
        /// or evict the last successful result. An oversized live request, in
        /// contrast, still owns its key until it ends or another request takes over.
        func retire() {
            lookup.key = nil
            replay = nil
        }
    }
    private var active: [UUID: Pending] = [:]
    private var entries: [Entry] = []
    private var generation = UUID()
    private var statisticsSession = UUID()
    private let capacity: Int
    private let byteLimit: Int
    private let now: () -> ContinuousClock.Instant
    private var expiry: Task<Void, Never>?

    init(capacity: Int = 32, byteLimit: Int = 4 * 1024 * 1024,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.capacity = capacity
        self.byteLimit = byteLimit
        self.now = now
    }

    /// Returns a completed local result synchronously, or delivers the live stream to receive.
    public func start(_ request: ModelRequest, note: UUID, refresh: Bool = false,
                      receive: @escaping @MainActor (StreamEvent) -> Void) throws -> String? {
        cancel(note: note)
        let lookup = try begin(request, note: note, refresh: refresh)
        if let result = lookup.result { return result }
        if let key = lookup.key, key.note == nil,
           let existing = active.values.first(where: { $0.lookup.key == key }) {
            if !refresh, let prefix = existing.replay {
                existing.receivers[note] = receive
                active[note] = existing
                record { $0.coalescedRequests += 1 }
                if !prefix.isEmpty { receive(.delta(prefix)) }
                return nil
            }
            existing.retire()
        }

        let pending = Pending(lookup)
        pending.receivers[note] = receive
        try pending.stream.start(request, onUsage: { [weak pending] in pending?.usage = $0 }) {
            [weak self, weak pending] event in
            guard let self, let pending else { return }
            self.deliver(event, to: pending)
        }
        active[note] = pending
        return nil
    }

    private func deliver(_ event: StreamEvent, to pending: Pending) {
        let terminal: Bool
        switch event {
        case .delta(let text):
            terminal = false
            if pending.firstText == nil { pending.firstText = now() }
            if let size = pending.replay?.utf8.count {
                if text.utf8.count <= byteLimit - size { pending.replay?.append(text) }
                else { pending.replay = nil }
            }
        case .completed, .failed:
            terminal = true
            // A receiver may restart synchronously while others still await this terminal.
            let lookup = pending.lookup, output = pending.replay
            pending.retire()
            if case .completed = event {
                complete(lookup, output: output, usage: pending.usage, firstText: pending.firstText)
            }
        }
        // A receiver can synchronously stop or replace another note's subscription.
        for (note, receive) in pending.receivers where active[note] === pending {
            if terminal { active[note] = nil }
            receive(event)
        }
    }

    public func cancel(note: UUID) {
        guard let pending = active.removeValue(forKey: note) else { return }
        pending.receivers[note] = nil
        if pending.receivers.isEmpty { pending.stream.cancel() }
    }

    func begin(_ request: ModelRequest, note: UUID, refresh: Bool = false) throws -> Lookup {
        try request.validateForSending()
        let config = request.configuration
        let start = now()
        guard config.resultCache != .off else {
            return Lookup(result: nil, key: nil, generation: generation, statisticsSession: statisticsSession, start: start)
        }
        let key = Key(note: config.resultCache == .note ? note : nil,
                      digest: SHA256.hash(data: try request.resultCacheKeyData()))
        var result: String?
        // A refresh hides the prior entry without extending its expiry, promoting
        // it in the LRU or pinning it outside the byte budget. Prefer a live join.
        if !refresh, let index = entries.firstIndex(where: { $0.key == key }),
           !active.values.contains(where: { $0.lookup.key == key }) {
            let entry = entries.remove(at: index)
            if entry.expires > start {
                entries.append(entry)
                result = entry.output
                record { $0.localHits += 1 }
            }
        }
        return Lookup(result: result, key: key, generation: generation, statisticsSession: statisticsSession, start: start)
    }

    /// Called only on a successful terminal event. Cancellation and partial responses never reach here.
    func complete(_ lookup: Lookup, output: String?, usage: ModelUsage? = nil,
                  firstText: ContinuousClock.Instant? = nil) {
        guard lookup.statisticsSession == statisticsSession, lookup.result == nil, output?.isEmpty != true else { return }
        let end = now()
        let first = firstText.map { lookup.start.duration(to: $0) }
        let elapsed = lookup.start.duration(to: end)
        record { $0.record(usage: usage, first: first, elapsed: elapsed) }
        // A slow request from another note must not replace a more recent retry.
        guard lookup.generation == generation, let key = lookup.key,
              !entries.contains(where: { $0.key == key && $0.started > lookup.start }) else { return }
        entries.removeAll { $0.key == key || $0.expires <= end }
        // A successful replacement supersedes the prior answer even if it
        // cannot itself fit. Failed and cancelled requests never reach here.
        guard let output, output.utf8.count <= byteLimit else { scheduleExpiry(); return }
        entries.append(Entry(key: key, output: output, started: lookup.start, expires: end + .seconds(600)))
        var bytes = entries.reduce(0) { $0 + $1.output.utf8.count }
        while entries.count > capacity || bytes > byteLimit { bytes -= entries.removeFirst().output.utf8.count }
        scheduleExpiry()
    }

    public func close(note: UUID) {
        cancel(note: note)
        entries.removeAll { $0.key.note == note }
    }

    /// Preserve results from presets pinned to their own model and allow switching back
    /// to a previous model within its TTL. Never retain entries across trust boundaries.
    public func configurationDidChange(from old: Configuration, to new: Configuration) {
        if old.resultCache != new.resultCache || old.apiMode != new.apiMode ||
            (try? APIEndpoint(old.apiBaseURL).normalizedURL) != (try? APIEndpoint(new.apiBaseURL).normalizedURL) {
            invalidate()
        }
    }

    public func invalidate() {
        generation = UUID()
        for pending in active.values { pending.retire() }
        expiry?.cancel()
        entries.removeAll()
    }

    public func reset() {
        invalidate()
        statisticsSession = UUID()
        sessionStatistics = CacheStatistics()
        statistics = CacheStatistics()
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let deadline = entries.map(\.expires).min() else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self else { return }
            let time = self.now()
            self.entries.removeAll { $0.expires <= time }
            self.scheduleExpiry()
        }
    }
}
