import Foundation

/// Aggregates token usage across all registered `ProviderAdapter`s and custom local JSONL events.
public final class UsageCollector: @unchecked Sendable {
    private let adapters: [ProviderAdapter]
    private let customEventsURL: URL
    private let lock = NSLock()
    private var cachedAllEvents: [TokenUsageEvent] = []
    private let customCache = IncrementalJSONL<[TokenUsageEvent]>()
    private var sourceRevisions: [UInt64]?
    private var nextOllamaPollAt = Date.distantPast
    private var ollamaFailures = 0
    private var ollamaInFlight = false
    public var logWatchDirectories: [URL] { adapters.compactMap(\.watchDirectory) + [customEventsURL.deletingLastPathComponent()] }
    package var codexLogChangeProbe: (@Sendable () -> Bool)? {
        let nativeLogs = adapters.compactMap { $0 as? CodexAdapter }
        guard !nativeLogs.isEmpty else { return nil }
        return { nativeLogs.contains { $0.hasPendingLogChanges() } }
    }
    private var cachedRateLimits: [AIProvider: RateLimitSnapshot] = [:]
    private var cachedLedgerInput = CodexLedgerInput.empty()
    private var cachedLocalModels: [LocalRunningModel] = []
    private let ollamaSession: URLSession
    private var scanTime: Date?
    private var modelStatus = "尚未查询 Ollama"

    public var lastScanAt: Date? { lock.withLock { scanTime } }
    public var ollamaStatus: String { lock.withLock { modelStatus } }

    public var sourceWarnings: [String] {
        adapters.compactMap { adapter in adapter.accessWarning }
            + lock.withLock { cachedLedgerInput.sourceAvailable ? [] : cachedLedgerInput.warnings }
    }

    public init(adapters: [ProviderAdapter]? = nil, customEventsURL: URL? = nil, ollamaSession: URLSession = .shared) {
        self.ollamaSession = ollamaSession
        self.adapters = adapters ?? [
            ClaudeCodeAdapter(),
            CodexAdapter(),
            AntigravityAdapter()
        ]
        if let customEventsURL {
            self.customEventsURL = customEventsURL
        } else {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tokenpulse")
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            self.customEventsURL = dir.appendingPathComponent("custom_events.jsonl")
        }
    }

    /// Appends a custom telemetry event to `~/.tokenpulse/custom_events.jsonl` and memory.
    public func recordCustomEvent(_ event: TokenUsageEvent) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(event),
           var line = String(data: data, encoding: .utf8) {
            line.append("\n")
            if let lineData = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: customEventsURL.path),
                   let handle = try? FileHandle(forWritingTo: customEventsURL) {
                    handle.seekToEndOfFile()
                    handle.write(lineData)
                    try? handle.close()
                } else {
                    FileManager.default.createFile(
                        atPath: customEventsURL.path,
                        contents: lineData,
                        attributes: [.posixPermissions: 0o600]
                    )
                }
            }
        }
        lock.lock()
        cachedAllEvents.append(event)
        sourceRevisions = nil
        lock.unlock()
    }

    private func loadCustomEvents() -> [TokenUsageEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return customCache.read(at: customEventsURL, initial: []) { events, data, _, _ in
            if let event = try? decoder.decode(TokenUsageEvent.self, from: data) { events.append(event) }
        }.state
    }

    /// Scans all adapters and returns a fresh `DashboardSnapshot` for the requested time window.
    public func collectSnapshot(window: TimeWindow = .today, now: Date = Date()) -> DashboardSnapshot {
        refreshLogCache(now: now)
        return snapshotFromCache(window: window, now: now)
    }

    /// Refreshes read-only log data without performing an unused period aggregation.
    public func refreshLogCache(now: Date = Date()) {
        refreshLogCache(now: now, onCodex: nil)
    }

    package func refreshStartupLogCache(now: Date, onCodex: (@Sendable (CodexLedgerInput) -> Void)?) {
        StartupLogScanPacer.$current.withValue(StartupLogScanPacer()) {
            refreshLogCache(now: now, onCodex: onCodex)
        }
    }

    /// Reports the native Codex result before scanning the other providers.
    public func refreshLogCache(now: Date, onCodex: (@Sendable (CodexLedgerInput) -> Void)?) {
        var events: [TokenUsageEvent] = []
        var rateLimits: [AIProvider: RateLimitSnapshot] = [:]
        var revisions: [UInt64] = []
        var cacheable = true
        var nativeLedger = CodexLedgerInput.empty(scannedAt: now)

        let indexedAdapters = Array(adapters.enumerated())
        let scanOrder = onCodex == nil ? indexedAdapters
            : indexedAdapters.filter { $0.element.provider == .codex } + indexedAdapters.filter { $0.element.provider != .codex }
        var scanned = [AdapterScanResult?](repeating: nil, count: adapters.count)
        var quotaPublished = false
        for (index, adapter) in scanOrder {
            if let onCodex, !quotaPublished && adapter.provider != .codex {
                onCodex(nativeLedger)
                quotaPublished = true
            }
            let result = adapter.scan()
            scanned[index] = result
            if adapter.provider == .codex, let ledger = result.ledgerInput {
                nativeLedger = CodexLedgerInput(events: ledger.events, observations: ledger.observations,
                    scannedAt: now, sourceAvailable: ledger.sourceAvailable, warnings: ledger.warnings, partialRead: ledger.partialRead)
            }
        }
        if !quotaPublished { onCodex?(nativeLedger) }
        for case let result? in scanned {
            if let revision = result.contentRevision { revisions.append(revision) } else { cacheable = false }
            events.append(contentsOf: result.events)
            if let rl = result.rateLimit { rateLimits[result.provider] = rl }
        }

        events.append(contentsOf: loadCustomEvents())
        revisions.append(customCache.revision)
        let unchanged = cacheable && lock.withLock { sourceRevisions == revisions }
        if !unchanged { events.sort { $0.timestamp > $1.timestamp } }

        lock.lock()
        if !unchanged { cachedAllEvents = events }
        sourceRevisions = cacheable ? revisions : nil
        cachedRateLimits = rateLimits
        cachedLedgerInput = nativeLedger
        scanTime = now
        lock.unlock()
    }

    /// One atomic native-source snapshot; never includes custom Codex events.
    public func ledgerInputFromCache() -> CodexLedgerInput { lock.withLock { cachedLedgerInput } }

    /// Recomputes snapshot for another `TimeWindow` using the most recently scanned events in memory.
    public func snapshotFromCache(window: TimeWindow, now: Date = Date()) -> DashboardSnapshot {
        lock.lock()
        let events = cachedAllEvents
        let rateLimits = cachedRateLimits
        let localModels = cachedLocalModels
        lock.unlock()

        return Self.buildSnapshot(
            allEvents: events,
            rateLimits: rateLimits,
            runningLocalModels: localModels,
            window: window,
            now: now
        )
    }

    /// Polls local Ollama (`http://127.0.0.1:11434/api/ps`) asynchronously.
    public func refreshOllamaModels() async -> [LocalRunningModel] {
        await refreshOllamaModelsIfDue(now: Date(), force: true)
    }

    public func refreshOllamaModelsIfDue(now: Date, force: Bool = false) async -> [LocalRunningModel] {
        let shouldPoll = lock.withLock {
            guard !ollamaInFlight, force || now >= nextOllamaPollAt else { return false }
            ollamaInFlight = true
            return true
        }
        guard shouldPoll else { return lock.withLock { cachedLocalModels } }
        func finish(_ models: [LocalRunningModel], status: String, success: Bool) -> [LocalRunningModel] {
            lock.withLock {
                cachedLocalModels = models
                modelStatus = status
                ollamaInFlight = false
                ollamaFailures = success ? 0 : min(2, ollamaFailures + 1)
                nextOllamaPollAt = now.addingTimeInterval(success ? 15 : (ollamaFailures == 1 ? 30 : 60))
            }
            return models
        }
        let url = URL(string: "http://127.0.0.1:11434/api/ps")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.2
        do {
            let (data, response) = try await ollamaSession.data(for: request)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else {
                return finish([], status: "Ollama 返回无效响应 · 稍后重试", success: false)
            }
            let parsed: [LocalRunningModel] = models.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                let size = (item["size"] as? Int64) ?? Int64((item["size"] as? Int) ?? 0)
                let vram = (item["size_vram"] as? Int64) ?? Int64((item["size_vram"] as? Int) ?? 0)
                let expires = LogDateParser.parse(item["expires_at"] as? String)
                return LocalRunningModel(name: name, sizeBytes: size, vramBytes: vram, expiresAt: expires)
            }
            return finish(parsed, status: parsed.isEmpty ? "Ollama 已连接，暂无运行模型" : "Ollama：\(parsed.count) 个运行模型", success: true)
        } catch {
            return finish([], status: "Ollama 未连接 · 自动延后重试", success: false)
        }
    }

    public static func buildSnapshot(
        allEvents: [TokenUsageEvent],
        rateLimits: [AIProvider: RateLimitSnapshot],
        runningLocalModels: [LocalRunningModel],
        window: TimeWindow,
        now: Date = Date()
    ) -> DashboardSnapshot {
        let cal = Calendar.current
        let cutoff = window.startDate(now: now, calendar: cal)
        let filtered: [TokenUsageEvent]
        if let cutoff {
            filtered = allEvents.filter { $0.hasKnownTimestamp && $0.timestamp >= cutoff }
        } else {
            filtered = allEvents
        }

        let fiveMinAgo = now.addingTimeInterval(-300)
        var recentFiveMinTokens = 0
        var recentFiveMinCost = 0.0
        var antigravityFiveMinuteTokens = 0
        for ev in allEvents {
            if ev.hasKnownTimestamp && ev.timestamp >= fiveMinAgo && ev.timestamp <= now.addingTimeInterval(60) {
                recentFiveMinTokens += ev.totalTokens
                recentFiveMinCost += ev.costUSD
                if ev.provider == .antigravity, ev.timestamp <= now {
                    antigravityFiveMinuteTokens += ev.inputTokens + ev.outputTokens
                }
            }
        }

        var totalInput = 0
        var totalCacheWrite = 0
        var totalCacheRead = 0
        var totalOutput = 0
        var totalReasoning = 0
        var totalCost = 0.0
        var totalSaved = 0.0
        var allSessions = Set<String>()

        var byProvider: [AIProvider: [TokenUsageEvent]] = [:]
        for ev in filtered {
            totalInput += ev.inputTokens
            totalCacheWrite += ev.cacheWriteTokens
            totalCacheRead += ev.cacheReadTokens
            totalOutput += ev.outputTokens
            totalReasoning += ev.reasoningTokens
            totalCost += ev.costUSD
            totalSaved += ev.savedByCacheUSD
            allSessions.insert("\(ev.provider.rawValue):\(ev.sessionId)")
            byProvider[ev.provider, default: []].append(ev)
        }

        // Include providers with active rateLimits even if 0 events in current window
        let activeProviders = Set(byProvider.keys).union(rateLimits.keys)
        var providerSummaries: [ProviderSummary] = []

        for provider in activeProviders {
            let pEvents = byProvider[provider] ?? []
            var pInput = 0
            var pCacheWrite = 0
            var pCacheRead = 0
            var pOutput = 0
            var pReasoning = 0
            var pCost = 0.0
            var pSaved = 0.0
            var sessions = Set<String>()
            var modelCounts: [String: Int] = [:]
            var lastActive: Date?

            for ev in pEvents {
                pInput += ev.inputTokens
                pCacheWrite += ev.cacheWriteTokens
                pCacheRead += ev.cacheReadTokens
                pOutput += ev.outputTokens
                pReasoning += ev.reasoningTokens
                pCost += ev.costUSD
                pSaved += ev.savedByCacheUSD
                sessions.insert(ev.sessionId)
                modelCounts[ev.model, default: 0] += ev.totalTokens
                if ev.hasKnownTimestamp && (lastActive == nil || ev.timestamp > lastActive!) {
                    lastActive = ev.timestamp
                }
            }

            let topModels = modelCounts
                .sorted { $0.value > $1.value }
                .prefix(3)
                .map { $0.key }

            providerSummaries.append(
                ProviderSummary(
                    provider: provider,
                    eventCount: pEvents.count,
                    sessionCount: sessions.count,
                    inputTokens: pInput,
                    cacheWriteTokens: pCacheWrite,
                    cacheReadTokens: pCacheRead,
                    outputTokens: pOutput,
                    reasoningTokens: pReasoning,
                    costUSD: pCost,
                    savedByCacheUSD: pSaved,
                    lastActiveAt: lastActive,
                    topModels: topModels,
                    rateLimit: rateLimits[provider]
                )
            )
        }

        providerSummaries.sort {
            if $0.totalTokens != $1.totalTokens {
                return $0.totalTokens > $1.totalTokens
            }
            return $0.provider.displayName < $1.provider.displayName
        }

        // Build 7-day daily trend chart
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd"
        let startOfToday = cal.startOfDay(for: now)
        var dailyPoints: [DailyTokenPoint] = []

        for offset in stride(from: -6, through: 0, by: 1) {
            guard let dayStart = cal.date(byAdding: .day, value: offset, to: startOfToday),
                  let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { continue }
            var up = 0
            var down = 0
            var cost = 0.0
            for ev in allEvents {
                if ev.hasKnownTimestamp && ev.timestamp >= dayStart && ev.timestamp < dayEnd {
                    up += ev.upstreamTokens
                    down += ev.downstreamTokens
                    cost += ev.costUSD
                }
            }
            dailyPoints.append(
                DailyTokenPoint(
                    date: dayStart,
                    dateLabel: formatter.string(from: dayStart),
                    upstreamTokens: up,
                    downstreamTokens: down,
                    costUSD: cost
                )
            )
        }

        return DashboardSnapshot(
            generatedAt: now,
            window: window,
            totalInputTokens: totalInput,
            totalCacheWriteTokens: totalCacheWrite,
            totalCacheReadTokens: totalCacheRead,
            totalOutputTokens: totalOutput,
            totalReasoningTokens: totalReasoning,
            totalCostUSD: totalCost,
            totalSavedByCacheUSD: totalSaved,
            totalSessions: allSessions.count,
            totalEvents: filtered.count,
            recentFiveMinTokens: recentFiveMinTokens,
            recentFiveMinCostUSD: recentFiveMinCost,
            providers: providerSummaries,
            dailyTrend: dailyPoints,
            recentEvents: Array(filtered.prefix(25)),
            runningLocalModels: runningLocalModels,
            unknownTimestampEventCount: allEvents.filter { !$0.hasKnownTimestamp }.count,
            antigravityFiveMinuteTokens: antigravityFiveMinuteTokens
        )
    }
}
