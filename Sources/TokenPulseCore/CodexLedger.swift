import Foundation

/// A quota observation whose fields were explicitly present and valid in a native Codex log.
public struct QuotaObservation: Codable, Sendable, Equatable {
    public let observedAt: Date
    public let windowRole: String
    public let windowMinutes: Int
    public let resetsAt: Date
    public let usedPercent: Double
    public let planType: String?
    public init(observedAt: Date, windowRole: String, windowMinutes: Int, resetsAt: Date, usedPercent: Double, planType: String? = nil) {
        self.observedAt = observedAt; self.windowRole = windowRole; self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt; self.usedPercent = usedPercent; self.planType = planType
    }
    public var inferredStart: Date { resetsAt.addingTimeInterval(-Double(windowMinutes) * 60) }
    public var isValidWeeklyObservation: Bool { windowMinutes == 10080 && isValid }
    public var isValid: Bool {
        (1...525600).contains(windowMinutes) && usedPercent.isFinite && (0...100).contains(usedPercent)
            && observedAt.timeIntervalSince1970.isFinite && resetsAt.timeIntervalSince1970.isFinite
            && resetsAt.timeIntervalSince1970 > 0 && resetsAt.timeIntervalSince1970 <= 253402300799
            && observedAt >= inferredStart && observedAt < resetsAt
    }

    public var remainingPercent: Double { 100 - usedPercent }
    public var isLow: Bool { remainingPercent <= 20 }
    public func isExpired(at now: Date) -> Bool { resetsAt <= now }

    /// Pick the most recent observation before considering expiry. An older
    /// overlapping reset cannot become current again when the newest one expires.
    public static func latestByWindow(_ observations: [Self], at now: Date) -> [Self] {
        var selected: [Int: Self] = [:]
        for observation in observations where observation.isValid && observation.observedAt <= now {
            if let old = selected[observation.windowMinutes], !precedes(old, observation) { continue }
            selected[observation.windowMinutes] = observation
        }
        return selected.values.sorted { $0.windowMinutes < $1.windowMinutes }
    }

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.observedAt != rhs.observedAt { return lhs.observedAt < rhs.observedAt }
        if lhs.resetsAt != rhs.resetsAt { return lhs.resetsAt < rhs.resetsAt }
        if lhs.usedPercent != rhs.usedPercent { return lhs.usedPercent < rhs.usedPercent }
        if lhs.planType != rhs.planType { return (lhs.planType ?? "") < (rhs.planType ?? "") }
        return lhs.windowRole < rhs.windowRole
    }
}

/// Captured before custom events are mixed into the normal dashboard totals.
public struct CodexLedgerInput: Sendable {
    public let events: [TokenUsageEvent]
    public let observations: [QuotaObservation]
    public let scannedAt: Date?
    public let sourceAvailable: Bool
    public let warnings: [String]
    public let partialRead: Bool
    public init(events: [TokenUsageEvent] = [], observations: [QuotaObservation] = [], scannedAt: Date? = nil,
                sourceAvailable: Bool = false, warnings: [String] = [], partialRead: Bool = false) {
        self.events = events; self.observations = observations; self.scannedAt = scannedAt
        self.sourceAvailable = sourceAvailable; self.warnings = warnings
        self.partialRead = partialRead
    }
    public static func empty(scannedAt: Date? = nil) -> Self { Self(scannedAt: scannedAt) }

    public func latestQuotas(at now: Date) -> [QuotaObservation] {
        sourceAvailable || partialRead ? QuotaObservation.latestByWindow(observations, at: now) : []
    }
}

public struct LedgerUsageTotals: Codable, Sendable, Equatable {
    public var inputTokens: Int = 0
    public var cacheWriteTokens: Int = 0
    public var cacheReadTokens: Int = 0
    public var outputTokens: Int = 0
    public var reasoningTokens: Int = 0
    public var inputCostUSD: Double = 0
    public var cacheWriteCostUSD: Double = 0
    public var cacheReadCostUSD: Double = 0
    public var outputCostUSD: Double = 0
    public var estimatedUSD: Double = 0
    public var cacheSavedUSD: Double = 0
    public var sessions: Int = 0
    public var events: Int = 0
    public var totalTokens: Int { inputTokens + cacheWriteTokens + cacheReadTokens + outputTokens }
    public var upstreamTokens: Int { inputTokens + cacheWriteTokens + cacheReadTokens }
    public var cacheHitRatio: Double { upstreamTokens > 0 ? Double(cacheReadTokens) / Double(upstreamTokens) : 0 }
    public init() { }
}

private struct LedgerUsageAccumulator {
    private var totals = LedgerUsageTotals()
    private var sessions = Set<String>()

    mutating func add(_ event: TokenUsageEvent, rate: PricingEngine.ModelRate) {
        totals.inputTokens += event.inputTokens
        totals.cacheWriteTokens += event.cacheWriteTokens
        totals.cacheReadTokens += event.cacheReadTokens
        totals.outputTokens += event.outputTokens
        totals.reasoningTokens += event.reasoningTokens
        totals.inputCostUSD += Double(event.inputTokens) * rate.inputPerMillion / 1e6
        totals.cacheWriteCostUSD += Double(event.cacheWriteTokens) * rate.cacheWritePerMillion / 1e6
        totals.cacheReadCostUSD += Double(event.cacheReadTokens) * rate.cacheReadPerMillion / 1e6
        totals.outputCostUSD += Double(event.outputTokens) * rate.outputPerMillion / 1e6
        totals.estimatedUSD += event.costUSD
        totals.cacheSavedUSD += event.savedByCacheUSD
        totals.events += 1
        sessions.insert(event.sessionId)
    }

    var summary: LedgerUsageTotals {
        var result = totals
        result.sessions = sessions.count
        return result
    }
}

public struct LedgerModelSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { model }
    public let model: String
    public let totals: LedgerUsageTotals
    public let pricingBasis: String
}
public struct LedgerDailySummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { dateLabel }
    public let dateLabel: String
    public let totals: LedgerUsageTotals
}
public enum UsageReportKind: String, Codable, Sendable { case weekly, custom }

/// Numbers only. No event IDs, session IDs, raw log paths or message text are serialised.
public struct UsageReportSnapshot: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: UsageReportKind
    public let startAt: Date
    public let endAt: Date
    public internal(set) var cutoffAt: Date
    public internal(set) var generatedAt: Date
    public let timeZoneIdentifier: String
    public let timeZoneOffsetSeconds: Int
    public let totals: LedgerUsageTotals
    public let models: [LedgerModelSummary]
    public let days: [LedgerDailySummary]
    public let quotaUsedPercent: Double?
    public let quotaRecordedAt: Date?
    public let nextResetAt: Date?
    public let planType: String?
    public let cycleStartInferred: Bool
    public let pricingVersion: String
    public let unknownTimestampEvents: Int
    public var warnings: [String]
    public var archived: Bool
    public var isEnded: Bool { archived || endAt <= generatedAt }
    public var quotaStatus: String {
        guard kind == .weekly else { return "自定义时间范围，配额未与此区间对应" }
        if isEnded { return "周期已结束，百分比为末次观测，等待新周期日志" }
        return quotaUsedPercent == nil ? "配额信息不足" : "日志中的周配额记录"
    }
}

public enum LedgerReportError: Error, LocalizedError {
    case invalidRange, sourceUnavailable
    public var errorDescription: String? {
        switch self {
        case .invalidRange: return "开始时间必须早于结束时间，且不能晚于统计时刻。"
        case .sourceUnavailable: return "Codex 原生日志暂不可用，请先检查数据源；不能将不可读日志当作零用量。"
        }
    }
}

public struct QuotaResetCounts: Sendable, Equatable {
    /// A missing count means no valid observations for that window.
    public let fiveHour: Int?
    public let weekly: Int?
}

public enum CodexLedgerEngine {
    public static func observedResetCounts(input: CodexLedgerInput, now: Date) -> QuotaResetCounts? {
        guard input.sourceAvailable else { return nil }
        let cutoff = now.addingTimeInterval(-30 * 86400)
        var fiveHourEnds = Set<Date>()
        var weeklyEnds = Set<Date>()
        for observation in input.observations where observation.resetsAt >= cutoff && observation.observedAt <= now {
            switch observation.windowMinutes {
            case 300 where observation.isValid: fiveHourEnds.insert(observation.resetsAt)
            case 10080 where observation.isValid: weeklyEnds.insert(observation.resetsAt)
            default: break
            }
        }
        return QuotaResetCounts(fiveHour: confirmedResetCount(fiveHourEnds, windowMinutes: 300),
                                weekly: confirmedResetCount(weeklyEnds, windowMinutes: 10080))
    }

    private static func confirmedResetCount(_ ends: Set<Date>, windowMinutes: Int) -> Int? {
        let duration = Double(windowMinutes) * 60
        var previousEnd: Date?
        var count = 0
        for end in ends.sorted() {
            if let previousEnd {
                // A later, non-overlapping window confirms one transition. A gap
                // between observed windows gives no evidence for intervening cycles.
                guard end.timeIntervalSince(previousEnd) >= duration else { continue }
                count += 1
            }
            previousEnd = end
        }
        return previousEnd == nil ? nil : count
    }

    public static func currentReport(input: CodexLedgerInput, now: Date = Date(), timeZone: TimeZone = .current) -> UsageReportSnapshot? {
        let groups = weeklyGroups(input: input, now: now)
        guard let latest = currentObservation(input: input, now: now),
              let group = groups[latest.resetsAt] else { return nil }
        return weeklyReport(input: input, group: group, ends: Array(groups.keys), now: now, timeZone: timeZone)
    }

    static func currentObservation(input: CodexLedgerInput, now: Date) -> QuotaObservation? {
        guard let latest = input.latestQuotas(at: now).first(where: { $0.isValidWeeklyObservation }),
              !latest.isExpired(at: now), latest.inferredStart <= now else { return nil }
        return latest
    }

    public static func reports(input: CodexLedgerInput, now: Date = Date(), timeZone: TimeZone = .current) -> [UsageReportSnapshot] {
        reports(input: input, now: now, timeZone: timeZone, excludingReportIDs: [], endingAfter: .distantPast)
    }

    // Persistence can discard immutable/cleared cycles before doing expensive totals.
    static func reports(input: CodexLedgerInput, now: Date, timeZone: TimeZone,
                        excludingReportIDs: Set<String>, endingAfter: Date) -> [UsageReportSnapshot] {
        let groups = weeklyGroups(input: input, now: now)
        let ends = groups.keys.sorted()
        return ends.compactMap { end in
            guard end > endingAfter, !excludingReportIDs.contains(weeklyID(end)), let group = groups[end] else { return nil }
            return weeklyReport(input: input, group: group, ends: ends, now: now, timeZone: timeZone)
        }.sorted { $0.endAt > $1.endAt }
    }

    private static func weeklyID(_ end: Date) -> String { "codex-weekly-\(Int(end.timeIntervalSince1970))" }

    private static func weeklyGroups(input: CodexLedgerInput, now: Date) -> [Date: [QuotaObservation]] {
        guard input.sourceAvailable else { return [:] }
        return Dictionary(grouping: input.observations.filter {
            $0.isValidWeeklyObservation && $0.observedAt <= now && $0.resetsAt > now.addingTimeInterval(-90 * 86400)
        }, by: { $0.resetsAt })
    }

    private static func weeklyReport(input: CodexLedgerInput, group: [QuotaObservation], ends: [Date],
                                     now: Date, timeZone: TimeZone) -> UsageReportSnapshot? {
        guard let latest = group.max(by: QuotaObservation.precedes), latest.inferredStart <= now else { return nil }
        let start = latest.inferredStart, end = latest.resetsAt
        var warnings = input.warnings
        if Set(group.compactMap { $0.planType }.filter { !$0.isEmpty }).count > 1 {
            warnings.append("同一周期观测到多个套餐标识，不能据此推断账号归属。")
        }
        if ends.contains(where: { $0 != end && $0 > start && $0.addingTimeInterval(-604800) < end }) {
            warnings.append("存在重叠或冲突的周周期；按本条重置记录推定，不合并候选周期或跨周期金额。")
        }
        return build(input: input, start: start, end: end, now: now, timeZone: timeZone, kind: .weekly,
                     observation: latest, warnings: warnings)
    }

    public static func customReport(input: CodexLedgerInput, start: Date, end: Date, now: Date = Date(), timeZone: TimeZone = .current) throws -> UsageReportSnapshot {
        guard input.sourceAvailable else { throw LedgerReportError.sourceUnavailable }
        guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
              start < end, start < now else { throw LedgerReportError.invalidRange }
        return build(input: input, start: start, end: end, now: now, timeZone: timeZone, kind: .custom,
                     observation: nil, warnings: input.warnings)
    }

    private static func build(input: CodexLedgerInput, start: Date, end: Date, now: Date, timeZone: TimeZone,
                              kind: UsageReportKind, observation: QuotaObservation?, warnings: [String]) -> UsageReportSnapshot {
        let cutoff = min(end, now)
        // Native-source provenance is ensured by the collector, never inferred from provider alone.
        var unknown = 0
        let events = input.events.filter { event in
            guard event.hasKnownTimestamp else { unknown += 1; return false }
            return event.timestamp >= start && event.timestamp < cutoff
        }.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = "yyyy-MM-dd"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        dateFormatter.calendar = calendar
        var dayEnd: Date?
        var dayLabel = ""
        var total = LedgerUsageAccumulator()
        var byModel: [String: LedgerUsageAccumulator] = [:]
        var byDay: [String: LedgerUsageAccumulator] = [:]
        var rates: [String: PricingEngine.ModelRate] = [:]
        for event in events {
            if dayEnd.map({ event.timestamp >= $0 }) ?? true {
                dayLabel = dateFormatter.string(from: event.timestamp)
                // A local day can be 23 or 25 hours around a DST transition.
                dayEnd = calendar.dateInterval(of: .day, for: event.timestamp)?.end
            }
            let rate: PricingEngine.ModelRate
            if let cached = rates[event.model] { rate = cached }
            else {
                rate = PricingEngine.rate(for: .codex, model: event.model)
                rates[event.model] = rate
            }
            total.add(event, rate: rate)
            byModel[event.model, default: LedgerUsageAccumulator()].add(event, rate: rate)
            byDay[dayLabel, default: LedgerUsageAccumulator()].add(event, rate: rate)
        }
        let models = byModel.map { model, accumulator in
            LedgerModelSummary(model: model, totals: accumulator.summary,
                pricingBasis: PricingEngine.basis(provider: .codex, model: model))
        }.sorted {
            if $0.totals.totalTokens != $1.totals.totalTokens { return $0.totals.totalTokens > $1.totals.totalTokens }
            return $0.model < $1.model
        }
        let days = byDay.map { date, accumulator in
            LedgerDailySummary(dateLabel: date, totals: accumulator.summary)
        }.sorted { $0.dateLabel < $1.dateLabel }
        var notes = warnings
        if unknown > 0 { notes.append("\(unknown) 条记录时间未知，已排除，不使用文件修改时间确定周期归属。") }
        notes.append("仅覆盖本机可读取的原生 Codex 日志，包含自动审批模型；不能视为账户完整账单或套餐固定美元额度。")
        return UsageReportSnapshot(id: kind == .weekly ? weeklyID(end) : "codex-custom-\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))",
            kind: kind, startAt: start, endAt: end, cutoffAt: cutoff, generatedAt: now,
            timeZoneIdentifier: timeZone.identifier, timeZoneOffsetSeconds: timeZone.secondsFromGMT(for: now),
            totals: total.summary, models: models, days: days, quotaUsedPercent: observation?.usedPercent,
            quotaRecordedAt: observation?.observedAt, nextResetAt: observation?.resetsAt, planType: observation?.planType,
            cycleStartInferred: kind == .weekly, pricingVersion: PricingEngine.catalogVersion,
            unknownTimestampEvents: unknown, warnings: Array(Set(notes)).sorted(), archived: false)
    }
}

public struct LedgerViewState: Sendable {
    public var current: UsageReportSnapshot?
    public var history: [UsageReportSnapshot]
    public var warning: String?
    public var sourceAvailable: Bool
    public var observedResetCounts: QuotaResetCounts?
    public init(current: UsageReportSnapshot? = nil, history: [UsageReportSnapshot] = [], warning: String? = nil,
                sourceAvailable: Bool = false, observedResetCounts: QuotaResetCounts? = nil) {
        self.current = current; self.history = history; self.warning = warning; self.sourceAvailable = sourceAvailable
        self.observedResetCounts = observedResetCounts
    }
}
