import Foundation
import Testing
@testable import TokenPulseCore

private func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
private let cycleStart = instant("2026-10-20T07:07:27Z")
private let cycleEnd = instant("2026-10-27T07:07:27Z")
private let reportNow = instant("2026-10-21T15:41:03Z")

private struct LedgerTestDirectory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("TokenPulse-ledger-" + UUID().uuidString, isDirectory: true)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    func remove() { try? FileManager.default.removeItem(at: url) }
}
private func quota(at: Date = instant("2026-10-21T09:00:00Z"), end: Date = cycleEnd, percent: Double = 100, role: String = "secondary", plan: String? = "team") -> QuotaObservation {
    QuotaObservation(observedAt: at, windowRole: role, windowMinutes: 10080, resetsAt: end, usedPercent: percent, planType: plan)
}
private func fixtureInput(now: Date = reportNow, available: Bool = true) -> CodexLedgerInput {
    let events = [
        TokenUsageEvent(id: "A", provider: .codex, model: "gpt-6.1-sol", timestamp: instant("2026-10-20T08:00:00Z"),
                        sessionId: "private-session-A", inputTokens: 1000, cacheReadTokens: 9000, outputTokens: 100, reasoningTokens: 20),
        TokenUsageEvent(id: "B", provider: .codex, model: "codex-auto-review", timestamp: instant("2026-10-21T10:00:00Z"),
                        sessionId: "private-session-B", inputTokens: 2000, cacheWriteTokens: 500, cacheReadTokens: 4000, outputTokens: 200, reasoningTokens: 30),
        TokenUsageEvent(id: "before", provider: .codex, model: "gpt-6.1-sol", timestamp: cycleStart.addingTimeInterval(-1),
                        sessionId: "outside", inputTokens: 900000, outputTokens: 0),
        TokenUsageEvent(id: "at-end", provider: .codex, model: "gpt-6.1-sol", timestamp: cycleEnd,
                        sessionId: "outside", inputTokens: 900000, outputTokens: 0),
        TokenUsageEvent(id: "undated", provider: .codex, model: "gpt-6.1-sol", timestamp: reportNow,
                        sessionId: "unknown", inputTokens: 900000, outputTokens: 0, hasKnownTimestamp: false)
    ]
    return CodexLedgerInput(events: available ? events : [], observations: available ? [quota()] : [], scannedAt: now, sourceAvailable: available)
}
private func quotaLine(timestamp: String? = "2026-10-21T09:00:00Z", role: String = "secondary", used: Any? = 100,
                       minutes: Any? = 10080, epoch: Any? = cycleEnd.timeIntervalSince1970) throws -> String {
    var window: [String: Any] = [:]
    if let used { window["used_percent"] = used }
    if let minutes { window["window_minutes"] = minutes }
    if let epoch { window["resets_at"] = epoch }
    var root: [String: Any] = ["payload": ["type": "token_count", "rate_limits": [role: window, "plan_type": "team"]]]
    if let timestamp { root["timestamp"] = timestamp }
    return String(data: try JSONSerialization.data(withJSONObject: root), encoding: .utf8)! + "\n"
}

@Suite("Codex quota ledger and reports")
struct CodexLedgerTests {
    @Test func equivalentCrossPlatformFixtureIncludesUsageAfterOneHundredPercent() throws {
        let report = try #require(CodexLedgerEngine.currentReport(input: fixtureInput(), now: reportNow, timeZone: TimeZone(secondsFromGMT: 0)!))
        #expect(report.startAt == cycleStart)
        #expect(report.endAt == cycleEnd)
        #expect(report.cutoffAt == reportNow)
        #expect(report.totals.totalTokens == 16800)
        #expect(report.totals.inputTokens == 3000)
        #expect(report.totals.cacheWriteTokens == 500)
        #expect(report.totals.cacheReadTokens == 13000)
        #expect(report.totals.outputTokens == 300)
        #expect(report.totals.reasoningTokens == 50)
        #expect(report.totals.sessions == 2 && report.totals.events == 2)
        #expect(abs(report.totals.estimatedUSD - 0.0159) < 1e-12)
        #expect(abs(report.totals.cacheSavedUSD - 0.0195) < 1e-12)
        #expect(report.quotaUsedPercent == 100)
        #expect(report.models.count == 2 && report.days.count == 2)
        #expect(report.unknownTimestampEvents == 1)
        #expect(report.cycleStartInferred && report.pricingVersion == "compat-v1")
    }

    @Test func currentSelectionAndArchivedExclusionPreserveConflictWarnings() throws {
        let previousEnd = cycleEnd.addingTimeInterval(-604800)
        let overlappingEnd = cycleEnd.addingTimeInterval(3600)
        let input = CodexLedgerInput(events: fixtureInput().events, observations: [
            quota(at: previousEnd.addingTimeInterval(-3600), end: previousEnd, percent: 70),
            quota(at: reportNow.addingTimeInterval(-1), end: overlappingEnd, percent: 10),
            quota(at: reportNow.addingTimeInterval(-2), percent: 90),
            quota(at: reportNow.addingTimeInterval(-1), percent: 95)
        ], sourceAvailable: true)
        let zone = TimeZone(secondsFromGMT: 0)!
        let all = CodexLedgerEngine.reports(input: input, now: reportNow, timeZone: zone)
        let current = try #require(CodexLedgerEngine.currentReport(input: input, now: reportNow, timeZone: zone))
        // Equal observation times prefer the later reset, as before the optimization.
        #expect(current.endAt == overlappingEnd)
        #expect(current == all.first { $0.id == current.id })
        let skippedIDs = Set(all.filter { $0.endAt != cycleEnd }.map(\.id))
        let remaining = CodexLedgerEngine.reports(input: input, now: reportNow, timeZone: zone,
            excludingReportIDs: skippedIDs, endingAfter: previousEnd)
        #expect(remaining == all.filter { $0.endAt == cycleEnd })
        #expect(remaining.first?.warnings.contains { $0.contains("重叠") } == true)
        #expect(CodexLedgerEngine.reports(input: input, now: reportNow, timeZone: zone,
            excludingReportIDs: [], endingAfter: overlappingEnd).isEmpty)
    }

    @Test func cachedRatesPreserveMixedModelComponentCostsAndStoredAmounts() throws {
        let rates = ["opus", "gpt-5", "haiku", "sonnet"]
        var events: [TokenUsageEvent] = []
        for index in 0..<80 {
            let event = TokenUsageEvent(id: "m\(index)", provider: .codex, model: rates[index % rates.count],
                timestamp: reportNow.addingTimeInterval(-Double(index + 1)), sessionId: "s\(index % 3)",
                inputTokens: 1000, cacheWriteTokens: 50, cacheReadTokens: 9000, outputTokens: 100,
                costUSD: Double(index) / 1000, savedByCacheUSD: Double(index) / 2000)
            events.append(event)
        }
        let report = try CodexLedgerEngine.customReport(input: CodexLedgerInput(events: events, sourceAvailable: true),
            start: cycleStart, end: reportNow, now: reportNow)
        #expect(abs(report.totals.estimatedUSD - events.reduce(0) { $0 + $1.costUSD }) < 1e-12)
        #expect(abs(report.totals.cacheSavedUSD - events.reduce(0) { $0 + $1.savedByCacheUSD }) < 1e-12)
        let expectedInput = events.reduce(0.0) { $0 + Double($1.inputTokens) * PricingEngine.rate(for: .codex, model: $1.model).inputPerMillion / 1e6 }
        #expect(abs(report.totals.inputCostUSD - expectedInput) < 1e-12)
        #expect(report.totals.sessions == 3 && report.totals.events == 80)
    }

    @Test func sharedDateParserSupportsOffsetsFractionsAndConcurrentScans() async {
        let expected = instant("2026-10-21T10:00:00Z")
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    for text in ["2026-10-21T10:00:00Z", "2026-10-21T10:00:00.000Z", "2026-10-21T18:00:00+08:00"] {
                        #expect(LogDateParser.parse(text) == expected)
                    }
                    #expect(LogDateParser.parse("broken") == nil)
                }
            }
        }
        #expect(LogDateParser.parse(nil) == nil)
        #expect(LogDateParser.parse("") == nil)
    }

    @Test func byteFilteredCodexLogsPreserveLineIDsModelsAndPartialAppends() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let file = temp.url.appendingPathComponent("中文日志.jsonl")
        func row(_ payload: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["timestamp": "2026-10-21T10:00:00Z", "payload": payload])
        }
        let ignored = try row(["type": "message", "text": String(repeating: "普通中文对话🧪", count: 1000) + "\u{2028}后续文本"])
        let settings = try row(["type": "thread_settings_applied", "thread_settings": ["model": "gpt-5"]])
        let usage = try row(["type": "token_count", "info": ["total_token_usage": ["input_tokens": 100, "output_tokens": 10]]])
        var data = ignored; data.append(contentsOf: [13, 10, 13, 10])
        data.append(settings); data.append(contentsOf: [13, 10]); data.append(usage)
        data.append(contentsOf: [13, 10]); data.append(Data("{\"payload\":{\"type\":\"token_count\"".utf8))
        try data.write(to: file)
        let adapter = CodexAdapter(baseDirectory: temp.url)
        let first = adapter.scan()
        #expect(first.events.count == 1)
        #expect(first.events.first?.id == "codex-中文日志-4")
        #expect(first.events.first?.model == "gpt-5" && first.events.first?.totalTokens == 110)
        #expect(adapter.scan().events.count == 1)
        // A damaged row does not prevent later valid JSONL rows from being read.
        data.append(contentsOf: [10, 0xFF, 10]); data.append(try row(["type": "token_count", "info": ["total_token_usage": ["input_tokens": 150, "output_tokens": 20]]]))
        try data.write(to: file)
        let appended = adapter.scan()
        #expect(appended.events.count == 2 && appended.events.reduce(0) { $0 + $1.totalTokens } == 170)
        try usage.write(to: file)
        #expect(adapter.scan().events.count == 1)
    }

    @Test func strictQuotaNeedsEveryOriginalFieldAndAcceptsEitherWindowRole() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let file = temp.url.appendingPathComponent("quota.jsonl")
        let lines = try quotaLine(role: "primary") + quotaLine(role: "secondary")
            + quotaLine(timestamp: nil) + quotaLine(timestamp: "broken") + quotaLine(used: nil)
            + quotaLine(used: true) + quotaLine(used: -1) + quotaLine(used: 101)
            + quotaLine(minutes: nil) + quotaLine(minutes: 300) + quotaLine(epoch: nil)
            + quotaLine(epoch: -1) + quotaLine(timestamp: "2026-10-28T09:00:00Z")
        try lines.write(to: file, atomically: true, encoding: .utf8)
        let result = CodexAdapter.parseDetailedRolloutFile(at: file, fallbackDate: reportNow)
        #expect(result.observations.count == 2)
        #expect(Set(result.observations.map(\.windowRole)) == Set(["primary", "secondary"]))
        #expect(result.events.isEmpty)
        let oldAPI = CodexAdapter.parseRolloutFile(at: file)
        #expect(oldAPI.events.isEmpty)
        #expect(oldAPI.rateLimit != nil)
    }

    @Test func secondaryOnlyRolloverKeepsDashboardAndLedgerOnTheSameObservation() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let file = temp.url.appendingPathComponent("rollover.jsonl")
        let formatter = ISO8601DateFormatter()
        let before = cycleEnd.addingTimeInterval(-60)
        let after = cycleEnd.addingTimeInterval(1)
        let nextReset = cycleEnd.addingTimeInterval(604800)
        let overlappingReset = cycleEnd.addingTimeInterval(3600)
        let shortReset = cycleEnd.addingTimeInterval(7200)
        let overlapping = try quotaLine(timestamp: formatter.string(from: before.addingTimeInterval(-60)),
            role: "secondary", used: 2, epoch: overlappingReset.timeIntervalSince1970)
        let old = try quotaLine(timestamp: formatter.string(from: before), role: "primary", used: 95)
        let short = try quotaLine(timestamp: formatter.string(from: before),
            role: "secondary", used: 40, minutes: 300, epoch: shortReset.timeIntervalSince1970)
        let fresh = try quotaLine(timestamp: formatter.string(from: after),
            role: "secondary", used: 5, epoch: nextReset.timeIntervalSince1970)
        try (overlapping + old + short + fresh).write(to: file, atomically: true, encoding: .utf8)
        let parsed = CodexAdapter.parseDetailedRolloutFile(at: file)
        let input = CodexLedgerInput(observations: parsed.observations, sourceAvailable: true)
        let store = CodexLedgerStore(directory: temp.url.appendingPathComponent("ledger"))
        let initial = input.latestQuotas(at: before)
        #expect(initial.map(\.windowMinutes) == [300, 10080])
        #expect(initial.last?.usedPercent == 95)
        #expect(store.update(input: input, now: before).current?.quotaUsedPercent == 95)
        #expect(input.latestQuotas(at: cycleEnd).last?.isExpired(at: cycleEnd) == true)
        #expect(store.update(input: input, now: cycleEnd).current == nil)
        #expect(input.latestQuotas(at: after).last?.windowRole == "secondary")
        #expect(input.latestQuotas(at: after).last?.usedPercent == 5)
        #expect(store.update(input: input, now: after).current?.quotaUsedPercent == 5)
    }

    @Test func unreadableOldLogKeepsLiveQuotaAndLeavesTheLedgerOnDiskIntact() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let logs = temp.url.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let active = logs.appendingPathComponent("active.jsonl")
        try quotaLine(used: 65).write(to: active, atomically: true, encoding: .utf8)
        let collector = UsageCollector(adapters: [CodexAdapter(baseDirectory: logs)],
                                       customEventsURL: temp.url.appendingPathComponent("custom.jsonl"))
        let store = CodexLedgerStore(directory: temp.url.appendingPathComponent("ledger"))
        collector.refreshLogCache(now: reportNow)
        let first = store.update(input: collector.ledgerInputFromCache(), now: reportNow)
        #expect(first.current?.quotaUsedPercent == 65)
        let saved = try Data(contentsOf: store.fileURL)

        let blocked = logs.appendingPathComponent("blocked.jsonl")
        try Data("{}\n".utf8).write(to: blocked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: blocked.path)
        try quotaLine(used: 85).write(to: active, atomically: true, encoding: .utf8)
        collector.refreshLogCache(now: reportNow.addingTimeInterval(1))
        let partial = collector.ledgerInputFromCache()
        #expect(partial.partialRead && !partial.sourceAvailable)
        #expect(partial.latestQuotas(at: reportNow).first?.usedPercent == 85)
        #expect(collector.sourceWarnings.contains { $0.contains("部分") })
        #expect(store.update(input: partial, now: reportNow).current == nil)
        #expect(try Data(contentsOf: store.fileURL) == saved)

        try FileManager.default.removeItem(at: blocked)
        collector.refreshLogCache(now: reportNow.addingTimeInterval(2))
        #expect(store.update(input: collector.ledgerInputFromCache(), now: reportNow).current?.quotaUsedPercent == 85)
    }

    @Test func currentCycleDoesNotInventResetAndConflictsRemainVisible() throws {
        let ended = CodexLedgerInput(observations: [quota()], sourceAvailable: true)
        #expect(CodexLedgerEngine.currentReport(input: ended, now: cycleEnd.addingTimeInterval(1)) == nil)
        let future = quota(at: reportNow.addingTimeInterval(100))
        #expect(CodexLedgerEngine.currentReport(input: CodexLedgerInput(observations: [future], sourceAvailable: true), now: reportNow) == nil)
        let input = CodexLedgerInput(events: fixtureInput().events,
            observations: [quota(percent: 98, plan: "pro"), quota(), quota(end: cycleEnd.addingTimeInterval(3600), percent: 50)], sourceAvailable: true)
        let reports = CodexLedgerEngine.reports(input: input, now: reportNow)
        #expect(reports.count == 2)
        #expect(reports.allSatisfy { $0.warnings.contains(where: { $0.contains("重叠") }) })
        #expect(reports.contains { $0.warnings.contains(where: { $0.contains("多个套餐") }) })
    }

    @Test func observedResetCountsSeparateDurationsAndIgnoreDuplicatesOverlapsAndGaps() throws {
        let cutoff = reportNow.addingTimeInterval(-30 * 86400)
        let nextShortEnd = cutoff.addingTimeInterval(5 * 3600)
        let nextObservedShortEnd = reportNow.addingTimeInterval(4 * 3600)
        let firstWeeklyEnd = reportNow.addingTimeInterval(-8 * 86400)
        func short(_ end: Date, observed: Date? = nil, role: String = "primary", used: Double = 45) -> QuotaObservation {
            QuotaObservation(observedAt: observed ?? end.addingTimeInterval(-60), windowRole: role,
                             windowMinutes: 300, resetsAt: end, usedPercent: used)
        }
        let observations = [
            short(nextObservedShortEnd, observed: reportNow), short(cutoff, role: "secondary"),
            short(cutoff.addingTimeInterval(60)), short(cutoff), short(nextShortEnd),
            short(cutoff.addingTimeInterval(-1)), short(reportNow.addingTimeInterval(9 * 3600)),
            short(reportNow.addingTimeInterval(-86400), used: .nan),
            quota(at: firstWeeklyEnd.addingTimeInterval(-1), end: firstWeeklyEnd, role: "primary"),
            quota(at: reportNow, end: firstWeeklyEnd.addingTimeInterval(14 * 86400))
        ]
        let input = CodexLedgerInput(observations: observations, sourceAvailable: true)
        let storeDirectory = try LedgerTestDirectory()
        defer { storeDirectory.remove() }
        let store = CodexLedgerStore(directory: storeDirectory.url)
        let counts = try #require(store.update(input: input, now: reportNow).observedResetCounts)
        #expect(counts.fiveHour == 2)
        #expect(counts.weekly == 1)
        #expect(store.clearHistory(now: reportNow).observedResetCounts == counts)
        #expect(store.update(input: .empty(), now: reportNow).observedResetCounts == nil)
    }

    @Test func observedResetCountsWaitForNextReadingAndAgeOutAtThirtyDays() throws {
        let old = quota(at: cycleEnd.addingTimeInterval(-1), end: cycleEnd)
        let next = quota(at: cycleEnd, end: cycleEnd.addingTimeInterval(7 * 86400), percent: 1)
        let input = CodexLedgerInput(observations: [next, old], sourceAvailable: true)
        let before = try #require(CodexLedgerEngine.observedResetCounts(input: input, now: cycleEnd.addingTimeInterval(-1)))
        #expect(before.fiveHour == nil)
        #expect(before.weekly == 0)
        let awaiting = CodexLedgerInput(observations: [old], sourceAvailable: true)
        #expect(CodexLedgerEngine.observedResetCounts(input: awaiting, now: cycleEnd)?.weekly == 0)
        #expect(CodexLedgerEngine.observedResetCounts(input: input, now: cycleEnd)?.weekly == 1)

        let thirtyDaysLater = cycleEnd.addingTimeInterval(30 * 86400)
        #expect(CodexLedgerEngine.observedResetCounts(input: input, now: thirtyDaysLater)?.weekly == 1)
        #expect(CodexLedgerEngine.observedResetCounts(input: input, now: thirtyDaysLater.addingTimeInterval(1))?.weekly == 0)
        #expect(CodexLedgerEngine.observedResetCounts(input: input, now: next.resetsAt.addingTimeInterval(30 * 86400 + 1))?.weekly == nil)
    }

    @Test func customRangeIsHalfOpenAndUsesFrozenLocalDayAcrossDST() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let start = instant("2026-11-01T05:00:00Z")
        let midnight = instant("2026-11-02T05:00:00Z")
        let end = midnight.addingTimeInterval(1)
        func event(_ id: String, _ stamp: Date) -> TokenUsageEvent {
            TokenUsageEvent(id: id, provider: .codex, model: "gpt-5", timestamp: stamp, sessionId: "same-session", inputTokens: 1, outputTokens: 0)
        }
        let input = CodexLedgerInput(events: [
            event("second-day", midnight), event("first-fold", start), event("end", end),
            event("last-second", midnight.addingTimeInterval(-1)), event("second-fold", start.addingTimeInterval(3600))
        ], sourceAvailable: true)
        let report = try CodexLedgerEngine.customReport(input: input, start: start, end: end, now: end.addingTimeInterval(1), timeZone: zone)
        #expect(report.totals.totalTokens == 4 && report.totals.sessions == 1)
        #expect(report.days.map(\.dateLabel) == ["2026-11-01", "2026-11-02"])
        #expect(report.days.map { $0.totals.totalTokens } == [3, 1])
        #expect(report.days.map { $0.totals.sessions } == [1, 1])
        #expect(report.quotaUsedPercent == nil && !report.cycleStartInferred)
        #expect(throws: LedgerReportError.self) { try CodexLedgerEngine.customReport(input: input, start: end, end: start) }
        #expect(throws: LedgerReportError.self) { try CodexLedgerEngine.customReport(input: .empty(), start: start, end: end) }
    }

    @Test func collectorSeparatesNativeCodexFromCustomCodexAndReusesDetailedCache() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let native = temp.url.appendingPathComponent("native"); try FileManager.default.createDirectory(at: native, withIntermediateDirectories: true)
        let file = native.appendingPathComponent("test.jsonl")
        let log = try quotaLine() + "{\"timestamp\":\"2026-10-21T10:00:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":100,\"output_tokens\":10}}}}\n"
        try log.write(to: file, atomically: true, encoding: .utf8)
        let custom = temp.url.appendingPathComponent("custom.jsonl")
        let extra = TokenUsageEvent(id: "manual", provider: .codex, model: "manual", timestamp: reportNow, sessionId: "custom", inputTokens: 999999, outputTokens: 0)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(extra); data.append(0x0A); try data.write(to: custom)
        let adapter = CodexAdapter(baseDirectory: native)
        let collector = UsageCollector(adapters: [adapter], customEventsURL: custom)
        _ = collector.collectSnapshot(window: .allTime, now: reportNow)
        let input = collector.ledgerInputFromCache()
        #expect(input.events.reduce(0) { $0 + $1.totalTokens } == 110)
        #expect(input.observations.count == 1)
        #expect(collector.snapshotFromCache(window: .allTime).grandTotalTokens == 1000109)
        let cached = adapter.scan().ledgerInput
        #expect(cached?.observations.count == 1 && cached?.events.count == 1)
        try "".write(to: file, atomically: true, encoding: .utf8)
        #expect(adapter.scan().ledgerInput?.observations.isEmpty == true)
        try FileManager.default.removeItem(at: native)
        _ = collector.collectSnapshot(window: .today, now: reportNow.addingTimeInterval(1))
        #expect(!collector.ledgerInputFromCache().sourceAvailable)
    }

    @Test func historyFreezesNumbersSurvivesDeletedLogsAndDoesNotWriteForClockOnlyChanges() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let store = CodexLedgerStore(directory: temp.url)
        _ = store.update(input: fixtureInput(), now: reportNow)
        let before = try Data(contentsOf: store.fileURL)
        _ = store.update(input: fixtureInput(now: reportNow.addingTimeInterval(10)), now: reportNow.addingTimeInterval(10))
        #expect(try Data(contentsOf: store.fileURL) == before)
        let reopened = CodexLedgerStore(directory: temp.url)
        _ = reopened.update(input: fixtureInput(now: reportNow.addingTimeInterval(20)), now: reportNow.addingTimeInterval(20))
        #expect(try Data(contentsOf: store.fileURL) == before)
        let closedAt = cycleEnd.addingTimeInterval(1)
        let closed = store.update(input: fixtureInput(now: closedAt), now: closedAt)
        #expect(closed.current == nil && closed.history.count == 1)
        #expect(closed.history[0].archived && closed.history[0].cutoffAt == cycleEnd)
        let sourceGone = store.update(input: fixtureInput(now: closedAt.addingTimeInterval(1), available: false), now: closedAt.addingTimeInterval(1))
        #expect(sourceGone.history[0].totals.totalTokens == 16800)
        #expect(sourceGone.warning?.contains("不可用") == true)
        let persisted = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!persisted.contains("private-session") && !persisted.contains("sessionId") && !persisted.contains(temp.url.path))
        let loaded = CodexLedgerStore(directory: temp.url).update(input: .empty(scannedAt: closedAt), now: closedAt)
        #expect(loaded.history.count == 1 && loaded.history[0].totals.totalTokens == 16800)
    }

    @Test func clearHistoryStaysClearedAcrossRestartsUntilExplicitRebuildAndRetentionIsNinetyDays() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let now = cycleEnd.addingTimeInterval(1)
        let input = fixtureInput(now: now)
        let store = CodexLedgerStore(directory: temp.url)
        #expect(store.update(input: input, now: now).history.count == 1)
        #expect(store.clearHistory(now: now).history.isEmpty)
        let reopened = CodexLedgerStore(directory: temp.url)
        #expect(reopened.update(input: input, now: now).history.isEmpty)
        #expect(reopened.rebuild(input: input, now: now).history.count == 1)
        let future = now.addingTimeInterval(91 * 86400)
        #expect(reopened.update(input: .empty(scannedAt: future), now: future).history.isEmpty)
    }

    @Test func corruptArchiveIsNotOverwrittenAndExplicitRebuildKeepsOriginalBackup() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let file = temp.url.appendingPathComponent("ledger.json")
        let corrupt = Data("{broken archive".utf8); try corrupt.write(to: file)
        let store = CodexLedgerStore(directory: temp.url)
        let state = store.update(input: fixtureInput(), now: reportNow)
        #expect(state.warning?.contains("损坏") == true)
        #expect(try Data(contentsOf: file) == corrupt)
        _ = store.clearHistory(now: reportNow)
        #expect(try Data(contentsOf: file) == corrupt)
        let repaired = store.rebuild(input: fixtureInput(), now: reportNow)
        #expect(repaired.current?.totals.totalTokens == 16800)
        #expect(repaired.warning == nil)
        let backup = try #require(FileManager.default.contentsOfDirectory(at: temp.url, includingPropertiesForKeys: nil).first { $0.lastPathComponent.contains(".corrupt-") })
        #expect(try Data(contentsOf: backup) == corrupt)
    }

    @Test func exportEscapesUntrustedModelsAndWritesOneFrozenBundleWithoutOverwrites() throws {
        let temp = try LedgerTestDirectory(); defer { temp.remove() }
        let input = CodexLedgerInput(events: [TokenUsageEvent(id: "private-event", provider: .codex, model: "=SUM(A1) <script>&\"", timestamp: reportNow.addingTimeInterval(-1), sessionId: "private-session", inputTokens: 1000, outputTokens: 20)], sourceAvailable: true)
        let report = try CodexLedgerEngine.customReport(input: input, start: cycleStart, end: reportNow, now: reportNow)
        let html = ReportExporter.html(report: report)
        #expect(html.contains("&lt;script&gt;") && !html.contains("<script>"))
        #expect(html.contains("default-src 'none'") && html.contains("@media print"))
        #expect(!html.contains("private-session") && !html.contains("private-event"))
        let csv = ReportExporter.csv(report: report)
        #expect(csv.contains("\"'=SUM(A1) <script>&\"\"\""))
        #expect(csv.contains("compat-v1") && !csv.contains("private-session"))
        let first = try ReportExporter.export(report: report, to: temp.url)
        let before = try Data(contentsOf: first.appendingPathComponent("report.html"))
        let second = try ReportExporter.export(report: report, to: temp.url)
        let preserved = try Data(contentsOf: first.appendingPathComponent("report.html"))
        #expect(first != second && before == preserved)
        let bom = try Data(contentsOf: first.appendingPathComponent("usage.csv"))
        #expect(Array(bom.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let marker = temp.url.appendingPathComponent("not-a-folder"); try Data("keep".utf8).write(to: marker)
        #expect(throws: (any Error).self) { try ReportExporter.export(report: report, to: marker) }
        #expect(try String(contentsOf: marker, encoding: .utf8) == "keep")
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path).allSatisfy { !$0.hasPrefix(".tokenpulse-export-") })
    }

    @Test func emptyReportExportsHeadersAndComponentCostsFollowActualModelRates() throws {
        let empty = try CodexLedgerEngine.customReport(input: CodexLedgerInput(sourceAvailable: true), start: cycleStart, end: reportNow, now: reportNow)
        #expect(empty.totals.totalTokens == 0 && ReportExporter.csv(report: empty).split(separator: "\n").count == 1)
        #expect(ReportExporter.html(report: empty).contains("没有可确认时间"))
        let event = TokenUsageEvent(id: "a", provider: .codex, model: "opus", timestamp: reportNow.addingTimeInterval(-1), sessionId: "a", inputTokens: 1_000_000, outputTokens: 0)
        let report = try CodexLedgerEngine.customReport(input: CodexLedgerInput(events: [event], sourceAvailable: true), start: cycleStart, end: reportNow, now: reportNow)
        #expect(report.totals.inputCostUSD == 15 && report.totals.estimatedUSD == 15)
        #expect(ReportExporter.html(report: report).contains("$15.00"))
    }
}
