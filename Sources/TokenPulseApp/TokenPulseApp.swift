import AppKit
import SwiftUI
import TokenPulseCore

@main
struct TokenPulseMainApp: App {
    @StateObject private var viewModel = AppViewModel()

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            DashboardPopoverView(viewModel: viewModel)
                .frame(width: 430)
                .background(DashboardVisibilityObserver { visible in
                    viewModel.dashboardVisibilityChanged(visible)
                })
        } label: {
            let compact = viewModel.displayMode.isCompactQuota
            let text = viewModel.menuBarText
            let highBurnRate = viewModel.snapshot.isHighBurnRate
            HStack(spacing: compact ? 2 : 4) {
                if viewModel.showsMenuBarQuotaWarning {
                    if let image = QuotaIndicator.menuBarWarningImage {
                        Image(nsImage: image).renderingMode(.original)
                    } else {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                    }
                } else if highBurnRate || !compact || text.isEmpty {
                    Image(systemName: highBurnRate ? "flame.fill" : "bolt.fill")
                }
                if !text.isEmpty {
                    Text(text)
                        .font(.system(size: 12, weight: .medium, design: compact ? .default : .monospaced))
                        .monospacedDigit()
                }
            }
            .help(["TokenPulse · \(viewModel.selectedWindow.title) · \(TokenFormatters.compactTokens(viewModel.snapshot.grandTotalTokens)) Token · \(TokenFormatters.usd(viewModel.snapshot.totalCostUSD))",
                   viewModel.quotaHelp].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityLabel(viewModel.quotaHelp.map { "TokenPulse AI 用量 · \($0)" } ?? "TokenPulse AI 用量")
        }
        .menuBarExtraStyle(.window)

    }
}

struct AntigravityQuotaDetails: View {
    let display: AppViewModel.AntigravityDisplay?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let display {
                let snapshot = display.snapshot
                let synced = snapshot.recordedAt.formatted(date: display.isStale ? .abbreviated : .omitted, time: .shortened)
                Text("CLI 账号标记 \(snapshot.account ?? "未知") · \(display.isStale ? "上次同步" : "同步于") \(synced)")
                    .foregroundStyle(.secondary)
                if snapshot.rows.isEmpty {
                    Text("CLI 暂未返回可用配额。").foregroundStyle(.secondary)
                } else if display.available.count < snapshot.rows.count {
                    Text("等待 Antigravity CLI 提供新配额，收到后自动更新。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(snapshot.rows, id: \.bucket) { row in
                    let reading = display.reading(for: row)
                    let color = reading.isHistorical ? Color.secondary : reading.indicator.color
                    HStack(alignment: .top) {
                        Circle().fill(color).frame(width: 6, height: 6).padding(.top, 4).accessibilityHidden(true)
                        Text(row.label)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(reading.detailText)
                                .fontWeight(.semibold)
                                .foregroundStyle(color)
                            Text("重置 \(row.resetsAt.formatted(date: .abbreviated, time: .shortened))")
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            } else {
                Text("等待 Antigravity CLI 状态行同步。").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
    }
}

struct DashboardPopoverView: View {
    @ObservedObject var viewModel: AppViewModel

    private var s: DashboardSnapshot { viewModel.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            windowPicker

            if s.isHighBurnRate {
                burnRateBanner
            }

            heroCardsSection
            if s.unknownTimestampEventCount > 0 {
                Text("\(s.unknownTimestampEventCount) 条记录时间未知，仅计入「全部」，不参与趋势和高消耗提醒。")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
            upstreamDownstreamBar
            if !viewModel.codexQuotas.isEmpty || s.providers.contains(where: { $0.provider == .codex && $0.rateLimit != nil }) {
                CodexQuotaView(observations: viewModel.codexQuotas, now: max(viewModel.quotaNow, s.generatedAt))
            }
            if viewModel.antigravityDisplay != nil || viewModel.showsAntigravityOverlay {
                antigravityQuotaSection
            }
            providerBreakdownSection
            sevenDayChartSection
            footerSection
        }
        .padding(14)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var antigravityQuotaSection: some View {
        DisclosureGroup {
            AntigravityQuotaDetails(display: viewModel.antigravityDisplay)
                .padding(.top, 6)
        } label: {
            HStack {
                Text("Antigravity CLI 配额").fontWeight(.semibold)
                Spacer()
                antigravityQuotaSummary(.fiveHours)
                antigravityQuotaSummary(.weekly)
            }
            .font(.system(size: 11))
        }
        .padding(8)
        .background(.quaternary.opacity(0.36), in: RoundedRectangle(cornerRadius: 8))
    }

    private func antigravityQuotaSummary(_ window: AntigravityQuota.Window) -> some View {
        let reading = viewModel.antigravityDisplay?.reading(for: window) ?? .pending
        return Text("\(window.shortLabel) \(reading.compactText)")
            .foregroundStyle(reading.isHistorical ? Color.secondary : reading.indicator.color)
            .monospacedDigit()
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack {
            HStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text("TokenPulse")
                            .font(.system(size: 14, weight: .bold))
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            let status = viewModel.dataStatus(at: context.date)
                            HStack(spacing: 5) {
                                Circle().fill(status == "LIVE" ? Color.green : Color.orange).frame(width: 6, height: 6)
                                Text(status).font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(status == "LIVE" ? Color.green : Color.orange)
                            }
                            .help(viewModel.statusHelp)
                        }
                    }
                    Text("macOS 本地 AI 上下行 Token 与配额实时监控")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                viewModel.copyShareSummary()
            } label: {
                Label(viewModel.copiedToast ? "已复制" : "分享卡片", systemImage: viewModel.copiedToast ? "checkmark.circle.fill" : "square.and.arrow.up")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                viewModel.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("立即刷新本地日志")
            .disabled(viewModel.isRefreshing)
        }
    }

    // MARK: - Window Picker

    private var windowPicker: some View {
        Picker("统计周期", selection: $viewModel.selectedWindow) {
            ForEach(TimeWindow.allCases) { win in
                Text(win.title).tag(win)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    // MARK: - High Burn Rate Alert

    private var burnRateBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "flame.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("高频 Token 消耗预警")
                    .font(.system(size: 11, weight: .bold))
                Text("过去 5 分钟消耗 \(TokenFormatters.compactTokens(s.recentFiveMinTokens)) (\(TokenFormatters.usd(s.recentFiveMinCostUSD)))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(8)
        .background(Color.orange.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Hero Metrics

    private var heroCardsSection: some View {
        HStack(spacing: 8) {
            metricTile(
                title: "总 Token 用量",
                value: TokenFormatters.compactTokens(s.grandTotalTokens),
                subtitle: "\(s.totalSessions) 会话 · \(s.totalEvents) 步",
                color: .blue
            )
            metricTile(
                title: "缓存命中率",
                value: TokenFormatters.percent(s.cacheHitRatio),
                subtitle: "已省 \(TokenFormatters.usd(s.totalSavedByCacheUSD))",
                color: .green
            )
            metricTile(
                title: "等效 API 价值",
                value: TokenFormatters.usd(s.totalCostUSD),
                subtitle: "内置兼容估算 · 非账单",
                color: .orange
            )
            .help(PricingEngine.estimateNotice)
        }
    }

    private func metricTile(title: String, value: String, subtitle: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    // MARK: - Upstream vs Downstream Bar

    private var upstreamDownstreamBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("↑ 上行 Prompt: \(TokenFormatters.compactTokens(s.totalUpstreamTokens))", systemImage: "arrow.up.circle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.cyan)
                Spacer()
                Text("含缓存读取 \(TokenFormatters.compactTokens(s.totalCacheReadTokens))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Label("↓ 下行 Output: \(TokenFormatters.compactTokens(s.totalDownstreamTokens))", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.purple)
            }

            GeometryReader { geo in
                let total = max(1, s.grandTotalTokens)
                let freshRatio = CGFloat(s.totalInputTokens + s.totalCacheWriteTokens) / CGFloat(total)
                let cacheRatio = CGFloat(s.totalCacheReadTokens) / CGFloat(total)
                let outRatio = CGFloat(s.totalDownstreamTokens) / CGFloat(total)

                HStack(spacing: 1) {
                    Rectangle()
                        .fill(Color.cyan)
                        .frame(width: max(2, geo.size.width * freshRatio))
                    Rectangle()
                        .fill(Color.teal.opacity(0.75))
                        .frame(width: max(0, geo.size.width * cacheRatio))
                    Rectangle()
                        .fill(Color.purple)
                        .frame(width: max(2, geo.size.width * outRatio))
                }
                .clipShape(Capsule())
            }
            .frame(height: 6)
        }
        .padding(9)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Provider Breakdown

    private var providerBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("AI 产品实时明细")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if s.providers.count > 3 {
                    Text("最近 3 / \(s.providers.count)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                if !s.runningLocalModels.isEmpty {
                    Text("Ollama 活跃: \(s.runningLocalModels.count)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                }
            }

            if s.providers.isEmpty {
                Text(s.unknownTimestampEventCount > 0 ? "部分用量时间未知，请切换至「全部」查看" : "当前时间窗口内暂无 AI Token 记录，可切换至「近 30 天」或「全部」查看")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ForEach(s.recentProviders) { p in
                    ProviderRowView(summary: p)
                }
            }
        }
    }

    // MARK: - 7-Day Trend Chart

    private var sevenDayChartSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("近 7 天 Token 趋势")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            let maxDay = max(1, s.dailyTrend.map(\.totalTokens).max() ?? 1)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(s.dailyTrend) { pt in
                    VStack(spacing: 3) {
                        Text(pt.totalTokens > 0 ? TokenFormatters.compactTokens(pt.totalTokens) : "-")
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(pt.totalTokens > 0 ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.15))
                            .frame(height: max(4, CGFloat(pt.totalTokens) / CGFloat(maxDay) * 38))
                        Text(pt.dateLabel)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(8)
            .background(Color.primary.opacity(0.035))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Menu {
                Toggle("在 Antigravity 输入框内展示", isOn: $viewModel.showsAntigravityOverlay)
                if viewModel.showsAntigravityOverlay {
                    Button("允许定位 Antigravity 输入框…") {
                        AntigravityOverlayController.requestPrecisePlacementPermission()
                    }
                }
                Divider()
                ForEach(MenuBarDisplayMode.allCases) { mode in
                    Button {
                        viewModel.displayMode = mode
                    } label: {
                        HStack {
                            Text(mode.label)
                            if viewModel.displayMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Toggle("低额度系统通知", isOn: Binding(get: { viewModel.quotaNotificationsEnabled },
                                                 set: { viewModel.setQuotaNotifications($0) }))
            } label: {
                Label("状态栏样式", systemImage: "menubar.rectangle")
                    .font(.system(size: 10.5))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            Text(viewModel.lastScanAt.map { "日志更新 " + $0.formatted(date: .omitted, time: .standard) } ?? "正在读取本地日志…")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .help(viewModel.statusHelp)

            Spacer()

            Button {
                viewModel.openLedger()
            } label: {
                Image(systemName: "book.closed")
            }
            .buttonStyle(.borderless)
            .help("配额账本与周报")
            .accessibilityLabel("打开配额账本与周报")

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .font(.system(size: 10.5))
            .buttonStyle(.borderless)
        }
        .padding(.top, 2)
    }
}

struct ProviderRowView: View {
    let summary: ProviderSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: summary.provider.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)

                Text(summary.provider.displayName)
                    .font(.system(size: 12, weight: .semibold))

                if let firstModel = summary.topModels.first {
                    Text(firstModel)
                        .font(.system(size: 9.5, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07))
                        .clipShape(Capsule())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text(TokenFormatters.compactTokens(summary.totalTokens))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))

                Text(TokenFormatters.usd(summary.costUSD))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.orange)
                    .frame(width: 56, alignment: .trailing)
                    .help(summary.topModels.map { PricingEngine.basis(provider: summary.provider, model: $0) }.joined(separator: "\n\n"))
            }

            HStack(spacing: 10) {
                Text("↑上行 \(TokenFormatters.compactTokens(summary.upstreamTokens))")
                Text("↓下行 \(TokenFormatters.compactTokens(summary.downstreamTokens))")
                Text("缓存命中 \(TokenFormatters.percent(summary.cacheHitRatio))")
                Spacer()
                Text("\(summary.sessionCount) 会话")
            }
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundStyle(.secondary)

        }
        .padding(8)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct CodexQuotaView: View {
    let observations: [QuotaObservation]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Codex 配额").font(.system(size: 10.5, weight: .semibold))
            if observations.isEmpty {
                Text("余量未知").font(.system(size: 9.5))
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(observations, id: \.windowMinutes) { observation in
                        quotaColumn(observation)
                    }
                }
            }
        }
        .foregroundStyle(.secondary)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func quotaColumn(_ observation: QuotaObservation) -> some View {
        let indicator = QuotaIndicator(usedPercent: observation.usedPercent, expired: observation.isExpired(at: now))
        let title = TokenFormatters.quotaWindow(observation.windowMinutes) + " 配额"
        let status = indicator.percentText.map { "剩余 \($0) · \(indicator.status)" } ?? indicator.status
        let reset = TokenFormatters.quotaResetCountdown(observation.resetsAt, now: now)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title)
                Spacer(minLength: 4)
                indicator.dot
                Text(status)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            }
            .font(.system(size: 9.5, weight: .medium))
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.10))
                    .overlay(alignment: .leading) {
                        if let remaining = indicator.remainingPercent, remaining > 0 {
                            Capsule().fill(indicator.color)
                                .frame(width: geometry.size.width * remaining / 100)
                        }
                    }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
            Text(reset)
                .font(.system(size: 9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help("配额记录于 \(observation.observedAt.formatted(date: .numeric, time: .standard))")
    }
}
