import Foundation
import Testing
@testable import TokenPulseCore

private final class EmptyAdapter: ProviderAdapter, @unchecked Sendable {
    let provider = AIProvider.codex
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.withLock { calls } }
    func scan() -> AdapterScanResult {
        lock.withLock { calls += 1 }
        return AdapterScanResult(provider: provider, events: [], rateLimit: RateLimitSnapshot(provider: provider,
            planType: nil, primaryUsedPercent: 55, primaryWindowMinutes: 300, primaryResetsAt: nil))
    }
}

private final class MockOllamaProtocol: URLProtocol, @unchecked Sendable {
    final class Responses: @unchecked Sendable {
        let lock = NSLock()
        var entries: [(Int, String)] = []
        private var calls = 0
        var count: Int { lock.withLock { calls } }
        func set(_ values: [(Int, String)]) { lock.withLock { entries = values; calls = 0 } }
        func next() -> (Int, String) { lock.withLock { calls += 1; return entries.isEmpty ? (500, "{}") : entries.removeFirst() } }
    }
    static let responses = Responses()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "127.0.0.1" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.responses.next()
        if status == -1 { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@Suite("Mac correctness regressions", .serialized)
struct MacRegressionTests {
    @Test func antigravitySpeedUsesTheWholeFiveMinuteWindowIndependentlyOfDashboardPeriod() {
        let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_796_200_000))
        let now = midnight.addingTimeInterval(60)
        func event(_ id: String, provider: AIProvider = .antigravity, offset: TimeInterval,
                   knownTimestamp: Bool = true) -> TokenUsageEvent {
            TokenUsageEvent(id: id, provider: provider, model: "fixture", timestamp: now.addingTimeInterval(offset),
                            sessionId: id, inputTokens: 200, cacheReadTokens: 2_000, outputTokens: 100,
                            hasKnownTimestamp: knownTimestamp)
        }
        let events = (0..<30).map { event("agy-\($0)", offset: -Double($0 + 100)) } + [
            event("first", offset: -300), event("last", offset: 0),
            event("too-old", offset: -301), event("future", offset: 1),
            event("undated", offset: 0, knownTimestamp: false), event("other", provider: .codex, offset: 0)
        ]
        let today = UsageCollector.buildSnapshot(allEvents: events, rateLimits: [:], runningLocalModels: [],
                                                 window: .today, now: now)
        let all = UsageCollector.buildSnapshot(allEvents: events, rateLimits: [:], runningLocalModels: [],
                                               window: .allTime, now: now)
        #expect(all.recentEvents.count == 25)
        #expect(today.antigravityFiveMinuteTokens == 32 * 300)
        #expect(all.antigravityFiveMinuteTokens == today.antigravityFiveMinuteTokens)
    }

    @Test func logTimestampFastPathKeepsLegacyPrecisionAndTimezoneFallback() throws {
        let whole = try #require(LogDateParser.parse("2026-12-01T03:11:01Z"))
        #expect(LogDateParser.parse("2026-12-01T11:11:01+08:00") == whole)
        #expect(LogDateParser.parse("2026-11-30T19:11:01-0800") == whole)
        #expect(LogDateParser.parse("2026-12-01T03:11:01.1Z") == whole.addingTimeInterval(0.1))
        #expect(LogDateParser.parse("2026-12-01T03:11:01.123456789Z") == whole.addingTimeInterval(0.123))
        #expect(LogDateParser.parse("2026-12-01T03:11:01.999999999Z") == whole.addingTimeInterval(0.999))
        #expect(LogDateParser.parse("2026-12-01T03:11:01.Z") == nil)
        #expect(LogDateParser.parse(nil) == nil)
    }

    @Test
    func undatedHistoryCannotBecomeRecentAfterAppendCacheOrRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("undated.jsonl")
        let content = "{\"message\":{\"usage\":{\"input_tokens\":300000}}}\n"
        let now = Date()
        try content.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-86400)], ofItemAtPath: file.path)
        func collector() -> UsageCollector {
            UsageCollector(adapters: [ClaudeCodeAdapter(baseDirectory: directory)], customEventsURL: directory.appendingPathComponent("none"))
        }
        func verify(_ collector: UsageCollector) {
            let today = collector.collectSnapshot(window: .today, now: now)
            #expect(today.grandTotalTokens == 0)
            #expect(today.unknownTimestampEventCount == 1)
            for period in TimeWindow.allCases {
                let snapshot = collector.snapshotFromCache(window: period, now: now)
                #expect(snapshot.grandTotalTokens == (period == .allTime ? 300000 : 0))
                #expect(snapshot.recentFiveMinTokens == 0)
                #expect(snapshot.dailyTrend.allSatisfy { $0.totalTokens == 0 })
                #expect(!snapshot.isHighBurnRate)
                if period == .allTime { #expect(snapshot.providers.first?.lastActiveAt == nil) }
            }
        }
        let initial = collector()
        verify(initial)
        try (content + "{}\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        verify(initial); verify(initial); verify(collector())
    }

    @Test
    func nativeTimestampFlagsAndCustomJSONContract() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sample.jsonl")
        try "{\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":10}}}}".write(to: file, atomically: true, encoding: .utf8)
        #expect(CodexAdapter.parseRolloutFile(at: file).events.first?.hasKnownTimestamp == false)
        try "{\"created_at\":\"invalid\",\"input_tokens\":10}".write(to: file, atomically: true, encoding: .utf8)
        #expect(AntigravityAdapter.parseTranscriptFile(at: file, sessionId: "test").first?.hasKnownTimestamp == false)
        let event = TokenUsageEvent(id: "custom", provider: .custom, model: "test", timestamp: Date(), sessionId: "test", inputTokens: 1, outputTokens: 0)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(event)
        #expect(!String(decoding: data, as: UTF8.self).contains("hasKnownTimestamp"))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(TokenUsageEvent.self, from: data).hasKnownTimestamp)
    }

    @Test
    func missingQuotaUseIsDistinctFromObservedZeroWithoutChangingJSON() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let log = """
        {"timestamp":"2026-10-21T08:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{},"secondary":{"used_percent":0}}}}
        """
        try log.write(to: file, atomically: true, encoding: .utf8)
        let quota = try #require(CodexAdapter.parseRolloutFile(at: file).rateLimit)
        #expect(quota.reportedPrimaryUsedPercent == nil)
        #expect(quota.reportedSecondaryUsedPercent == 0)
        let data = try JSONEncoder().encode(quota)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["primaryUsedPercent"] as? Double == 0)
        #expect(json["primaryUsageReported"] == nil)
    }

    @Test
    func quotaUsesNewestTimestampWithinFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let log = """
        {"timestamp":"2026-10-21T08:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":60,"resets_at":1792570000}}}}
        {"timestamp":"2026-10-21T07:00:00Z","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":20,"resets_at":1792560000}}}}
        """
        try log.write(to: file, atomically: true, encoding: .utf8)
        let result = CodexAdapter.parseRolloutFile(at: file)
        #expect(result.rateLimit?.primaryUsedPercent == 60)
        #expect(result.rateLimit?.primaryResetsAt == Date(timeIntervalSince1970: 1792570000))
    }

    @Test
    func malformedOllamaResponsesClearPreviouslyCachedModels() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockOllamaProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let collector = UsageCollector(adapters: [], customEventsURL: missing, ollamaSession: session)
        let success = "{\"models\":[{\"name\":\"test-model\",\"size\":100,\"size_vram\":50}]}"
        for invalid in [(200, "{}"), (200, "{\"models\":{}}"), (200, "broken"), (503, success)] {
            MockOllamaProtocol.responses.set([(200, success), invalid])
            #expect(await collector.refreshOllamaModels().count == 1)
            #expect(collector.snapshotFromCache(window: .today).runningLocalModels.count == 1)
            #expect(await collector.refreshOllamaModels().isEmpty)
            #expect(collector.snapshotFromCache(window: .today).runningLocalModels.isEmpty)
        }
    }

    @Test
    func ollamaBackgroundFailuresBackOffAndSuccessOrManualRefreshRecover() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockOllamaProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let collector = UsageCollector(adapters: [], customEventsURL: missing, ollamaSession: session)
        let success = "{\"models\":[{\"name\":\"test-model\"}]}"
        MockOllamaProtocol.responses.set([(-1, ""), (503, "{}"), (200, success), (200, "{\"models\":[]}"), (200, success)])
        let now = Date(timeIntervalSince1970: 1800000000)
        _ = await collector.refreshOllamaModelsIfDue(now: now)
        #expect(MockOllamaProtocol.responses.count == 1)
        _ = await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(29))
        #expect(MockOllamaProtocol.responses.count == 1)
        _ = await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(30))
        #expect(MockOllamaProtocol.responses.count == 2)
        _ = await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(89))
        #expect(MockOllamaProtocol.responses.count == 2)
        #expect(await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(90)).count == 1)
        _ = await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(104))
        #expect(MockOllamaProtocol.responses.count == 3)
        #expect(await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(105)).isEmpty)
        #expect(MockOllamaProtocol.responses.count == 4)
        #expect(await collector.refreshOllamaModelsIfDue(now: now.addingTimeInterval(106), force: true).count == 1)
        #expect(MockOllamaProtocol.responses.count == 5)
    }

    @Test
    func emptyAndQuotaOnlyCachesDoNotTriggerNewScans() {
        let adapter = EmptyAdapter()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let collector = UsageCollector(adapters: [adapter], customEventsURL: missing)
        #expect(collector.snapshotFromCache(window: .today).providers.isEmpty)
        #expect(adapter.count == 0)
        _ = collector.collectSnapshot()
        #expect(collector.snapshotFromCache(window: .today).providers.first?.rateLimit?.primaryUsedPercent == 55)
        #expect(adapter.count == 1)
    }

    @Test
    func countdownBoundariesAndMissingTime() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-10-21T04:00:00Z"))
        let zone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        #expect(TokenFormatters.quotaResetCountdown(now.addingTimeInterval(4980), now: now, timeZone: zone) == "约 1 小时 23 分后 · 13:23")
        #expect(TokenFormatters.quotaResetCountdown(now.addingTimeInterval(1), now: now, timeZone: zone) == "不到 1 分钟后 · 12:00")
        #expect(TokenFormatters.quotaResetCountdown(now, now: now, timeZone: zone).contains("待更新"))
        #expect(TokenFormatters.quotaResetCountdown(nil, now: now, timeZone: zone) == "日志未提供重置时间")
        #expect(TokenFormatters.quotaResetCountdown(now.addingTimeInterval(172800), now: now, timeZone: zone) == "约 2 天后 · 10/23 12:00")
        #expect(TokenFormatters.quotaResetCountdown(now.addingTimeInterval(3600), now: now, timeZone: zone) == "约 1 小时后 · 13:00")
    }

    @Test
    func sourceWarningDistinguishesMissingDirectoryFromWrongPathType() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(ClaudeCodeAdapter(baseDirectory: path).accessWarning == nil)
        try "not a directory".write(to: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: path) }
        #expect(ClaudeCodeAdapter(baseDirectory: path).accessWarning != nil)
    }
}
