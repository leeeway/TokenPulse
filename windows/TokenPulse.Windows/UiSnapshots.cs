using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace TokenPulse.Windows;

/// <summary>Render the actual WPF windows with synthetic data on Windows CI; never reads user logs.</summary>
internal static class UiSnapshots
{
    public static async Task CaptureAsync(string directory)
    {
        Directory.CreateDirectory(directory);
        // Keep all synthetic "today" records on one local date, even when CI runs
        // around midnight. Historical/expiry scenarios must not depend on wall time.
        var now = new DateTimeOffset(new DateTime(2026, 10, 21, 12, 0, 0, DateTimeKind.Local));
        var today = new UsageEvent("preview", Providers.Codex, "gpt-6.1-sol", now.AddMinutes(-1), "preview", 91000, 0, 1154000, 6600, 764, .81, 1.73);
        var events = new List<UsageEvent> { today };
        long[] history = [3250000, 2460000, 4230000, 0, 8760000, 3120000];
        for (var i = 0; i < history.Length; i++)
            events.Add(UsageEvent.Create("history-" + i, Providers.Codex, "gpt-6.1-sol", now.AddDays(i - 6), "history-" + i, history[i], 0, 0, 0));
        var quota = new RateLimit(Providers.Codex, null, new(29, 10080, now.AddDays(2)), null, now);
        SourceStatus[] sources = [new(Providers.Codex, @"C:\Users\Example\.codex\sessions", SourceState.Ready, "已读取 24 个日志文件"),
            new(Providers.Claude, @"C:\Users\Example\.claude\projects", SourceState.Missing, "未发现日志"),
            new(Providers.Antigravity, @"C:\Users\Example\.gemini\antigravity\brain", SourceState.Missing, "未发现日志"),
            new(Providers.Custom, @"C:\Users\Example\.tokenpulse\custom_events.jsonl", SourceState.Missing, "未发现日志")];
        var scan = new ScanResult(events, [quota], sources);
        var models = new OllamaResult([], "Ollama 未连接");
        var changed = 0;
        var settingsOpened = 0;
        var window = new MainWindow(() => { }, () => settingsOpened++, () => changed++);
        void RenderDashboard(DashboardSnapshot snapshot, ScanResult input, OllamaResult ollama)
        {
            // Fixtures model native observations separately from compatibility RateLimits.
            var observations = input.RateLimits.SelectMany(limit => new[] { limit.Primary, limit.Secondary }
                .OfType<QuotaWindow>().Where(q => q.UsageReported && q.WindowMinutes.HasValue && q.ResetsAt.HasValue)
                .Select(q => new QuotaObservation(
                    limit.UpdatedAt < q.ResetsAt!.Value ? limit.UpdatedAt : q.ResetsAt.Value.AddSeconds(-1),
                    "primary", q.WindowMinutes!.Value, q.ResetsAt.Value, q.UsedPercent, limit.PlanType)));
            var quotas = (input with { QuotaObservations = observations.ToArray() }).LatestQuotas(snapshot.GeneratedAt);
            window.UpdateQuota(quotas, snapshot.GeneratedAt, input.RateLimits.Count > 0);
            window.Render(snapshot, input, ollama);
        }

        try
        {
            await CaptureAntigravityAsync(directory, now);
            RenderDashboard(Aggregation.Build(scan, TimeWindow.Today, now), scan, models);
            await ShowAndCapture(window, directory, "dashboard-warning");
            foreach (var size in new[] { new Size(1920, 1080), new Size(2560, 1440), new Size(3840, 2160) })
                CaptureViewport(window, directory, $"dashboard-wide-{(int)size.Width}", size);
            window.OpenNearTray();
            await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            var restoreBounds = window.RestoreBounds;
            Ui.ToggleMaximize(window);
            await ShowAndCapture(window, directory, "dashboard-maximized");
            if (window.WindowState != WindowState.Maximized) throw new InvalidOperationException("Maximize did not enter the maximized state.");
            window.Close();
            window.OpenNearTray();
            if (window.WindowState != WindowState.Maximized) throw new InvalidOperationException("Reopening a maximized dashboard lost its window state.");
            Ui.ToggleMaximize(window);
            await ShowAndCapture(window, directory, "dashboard-restored");
            if (window.WindowState != WindowState.Normal || Math.Abs(window.RestoreBounds.Width - restoreBounds.Width) > 2
                || Math.Abs(window.RestoreBounds.Height - restoreBounds.Height) > 2)
                throw new InvalidOperationException("Restoring the dashboard did not preserve its normal bounds.");
            var radio = Descendants<RadioButton>(window).Single(r => Equals(r.Content, "近 7 天"));
            changed = 0;
            radio.IsChecked = true;
            if (window.SelectedWindow != TimeWindow.SevenDays || changed != 1) throw new InvalidOperationException("Time-window segment did not select correctly.");
            Descendants<RadioButton>(window).Single(r => Equals(r.Content, "今日")).IsChecked = true;
            window.Close();
            if (window.IsVisible) throw new InvalidOperationException("Closing the dashboard must hide it.");
            var calm = scan with { Events = events.Select(e => e == today ? e with { Timestamp = now.AddHours(-1) } : e).ToArray() };
            RenderDashboard(Aggregation.Build(calm, TimeWindow.Today, now), calm, models);
            await ShowAndCapture(window, directory, "dashboard-normal");
            VerifyQuotaStatus(window, "剩余 71% · 充足", Ui.Green);
            var empty = new ScanResult([], [], sources.Select(s => s with { State = SourceState.Missing, Message = "未发现日志" }).ToArray());
            RenderDashboard(Aggregation.Build(empty, TimeWindow.Today, now), empty, models);
            await ShowAndCapture(window, directory, "dashboard-empty");
            var large = new ScanResult([today with { InputTokens = 91_000_000, CacheReadTokens = 1_154_000_000, CostUSD = 1_234_567.8 }], [], sources);
            window.Width = 420;
            RenderDashboard(Aggregation.Build(large, TimeWindow.Today, now), large, models);
            await ShowAndCapture(window, directory, "dashboard-large-values");
            var more = new[]
            {
                today,
                UsageEvent.Create("codex-second", Providers.Codex, "gpt-5-codex", now.AddHours(-1), "preview", 12500, 1000, 32000, 800),
                UsageEvent.Create("claude", Providers.Claude, "claude-sonnet-4-5-long-model-name", now.AddHours(-1), "claude", 12500, 6000, 160000, 8500),
                UsageEvent.Create("gemini", Providers.Antigravity, "gemini-antigravity", now.AddHours(-1), "gemini", 40000, 0, 80000, 3000)
            };
            var mixed = new ScanResult(more, [quota with { Primary = new(95.2, 300, now.AddHours(2)), Secondary = new(29, 10080, now.AddDays(2)) }],
                sources.Select(s => s.Provider == Providers.Claude ? s with { State = SourceState.Error, Path = @"C:\Users\示例用户\开发工作区\自定义会话与日志\Claude Code\projects", Message = "访问失败：需要检查目录权限" } : s).ToArray());
            window.Width = 420; RenderDashboard(Aggregation.Build(mixed, TimeWindow.Today, now), mixed, new([new("qwen-local", 8_000_000_000, 6_000_000_000)], "Ollama 已连接"));
            await ShowAndCapture(window, directory, "dashboard-narrow-multiple");
            VerifyQuotaStatus(window, $"剩余 {4.8:0.#}% · 余量偏低", Ui.Brush("#CB3746"));
            if (!Descendants<TextBlock>(window).Any(t => t.Text == "重置 " + now.AddHours(2).LocalDateTime.ToString("MM/dd HH:mm")))
                throw new InvalidOperationException("Quota reset time is hidden from the card.");
            var modelToggle = Descendants<Button>(window).Single(b => Equals(b.Content, "最近 2 个模型  +"));
            modelToggle.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            // The four-second refresh must not collapse details the user is reading.
            RenderDashboard(Aggregation.Build(mixed, TimeWindow.Today, now), mixed, models);
            if (!Descendants<Button>(window).Contains(modelToggle))
                throw new InvalidOperationException("Unchanged refresh rebuilt interactive model rows.");
            await ShowAndCapture(window, directory, "dashboard-model-details");
            if (Descendants<StackPanel>(window).Count(p => p.Name == "ModelDetails" && p.Visibility == Visibility.Visible) != 1)
                throw new InvalidOperationException("Model expansion did not survive refresh.");
            var expired = mixed with { RateLimits = [quota with { Primary = new(95, 300, now.AddSeconds(-1)), Secondary = new(29, 10080, now.AddDays(2)) }] };
            RenderDashboard(Aggregation.Build(expired, TimeWindow.Today, now), expired, models);
            await ShowAndCapture(window, directory, "dashboard-expired-quota");
            VerifyQuotaStatus(window, "待更新", Ui.Muted);
            if (Descendants<Border>(window).Count(b => b.Name == "QuotaRemainingFill") != 1)
                throw new InvalidOperationException("Expired quota has a filled progress bar.");
            // Expiry must update even when the underlying log has not changed.
            RenderDashboard(Aggregation.Build(mixed, TimeWindow.Today, now), mixed, models);
            RenderDashboard(Aggregation.Build(mixed, TimeWindow.Today, now.AddHours(3)), mixed, models);
            VerifyQuotaStatus(window, "待更新", Ui.Muted);

            var boundaries = mixed with { RateLimits = [quota with { Primary = new(50, 300, now.AddHours(2)), Secondary = new(80, 10080, now.AddDays(2)) }] };
            RenderDashboard(Aggregation.Build(boundaries, TimeWindow.Today, now), boundaries, models);
            await ShowAndCapture(window, directory, "dashboard-quota-thresholds");
            VerifyQuotaStatus(window, "剩余 50% · 需留意", Ui.Brush("#C87016"));
            VerifyQuotaStatus(window, "剩余 20% · 余量偏低", Ui.Brush("#CB3746"));

            var noCapacity = mixed with { RateLimits = [quota with { Primary = new(100, 300, now.AddHours(2)),
                Secondary = new(0, 10080, now.AddDays(2)) { UsageReported = false } }] };
            RenderDashboard(Aggregation.Build(noCapacity, TimeWindow.Today, now), noCapacity, models);
            await ShowAndCapture(window, directory, "dashboard-quota-exhausted-unknown");
            VerifyQuotaStatus(window, "剩余 0% · 已用尽", Ui.Brush("#CB3746"));
            if (Descendants<Border>(window).Any(b => b.Name == "QuotaRemainingFill"))
                throw new InvalidOperationException("Exhausted or unknown quota has a filled progress bar.");
            window.UpdateQuota([], now, hasUnverified: true);
            VerifyQuotaStatus(window, "余量未知", Ui.Muted);
            var export = Descendants<Button>(window).Single(b => Equals(b.ToolTip, "导出当前周期的模型用量 CSV"));
            if (!export.IsEnabled) throw new InvalidOperationException("Rendered summary cannot be exported.");
            radio.IsChecked = true;
            if (export.IsEnabled) throw new InvalidOperationException("Export must wait for the new period's summary.");
            Descendants<RadioButton>(window).Single(r => Equals(r.Content, "今日")).IsChecked = true;
            RenderDashboard(Aggregation.Build(mixed, TimeWindow.Today, now), mixed, models);
            window.SetSourcesExpanded(true);
            Descendants<ScrollViewer>(window).Single(s => s.Name == "DashboardScroll").ScrollToEnd();
            await ShowAndCapture(window, directory, "dashboard-source-details");
            window.SetSourcesExpanded(false);
            Descendants<ScrollViewer>(window).Single(s => s.Name == "DashboardScroll").ScrollToTop();
            var disabled = new ScanResult([], [], sources.Select(s => s with { State = SourceState.Disabled, Message = "已关闭 · 不扫描" }).ToArray());
            RenderDashboard(Aggregation.Build(disabled, TimeWindow.Today, now), disabled, new([], "Ollama 查询已关闭"));
            await ShowAndCapture(window, directory, "dashboard-sources-disabled");
            if (!Descendants<TextBlock>(window).Any(t => t.Text == "日志扫描已关闭"))
                throw new InvalidOperationException("Disabled sources were presented as missing logs.");
            Descendants<Button>(window).Single(b => Equals(b.Content, "设置数据源"))
                .RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (settingsOpened != 1) throw new InvalidOperationException("Empty-state settings action was not wired.");
            RenderDashboard(Aggregation.Build(scan, TimeWindow.Today, now) with { AlertThresholds = new(0, 0) }, scan, models);
            if (Descendants<Border>(window).Single(b => b.Name == "HighBurnAlert").Visibility != Visibility.Collapsed)
                throw new InvalidOperationException("Disabled burn warning remains visible.");
            await ShowAndCapture(window, directory, "dashboard-alerts-disabled");
            window.SetDataPending();
            if (export.IsEnabled) throw new InvalidOperationException("Settings change left stale export enabled.");
            var uncertain = new ScanResult([today with { HasKnownTimestamp = false }], [],
                [new(Providers.Codex, sources[0].Path, SourceState.Warning,
                    "已读取 1 个文件 · 1 条用量记录 · 2 行 JSON 损坏，已跳过 · 1 个末行疑似未写完，等待追加 · 1 条时间未知，仅计入全部用量")]);
            window.SetSourcesExpanded(true);
            RenderDashboard(Aggregation.Build(uncertain, TimeWindow.Today, now), uncertain, models);
            if (Descendants<Border>(window).Single(b => b.Name == "HighBurnAlert").Visibility != Visibility.Collapsed
                || !Descendants<TextBlock>(window).Any(t => t.Text.StartsWith("1 条记录时间未知") && t.Visibility == Visibility.Visible && t.TextWrapping == TextWrapping.Wrap)
                || !Descendants<TextBlock>(window).Any(t => t.Text == "当前周期没有可确认时间的记录")
                || !Descendants<TextBlock>(window).Any(t => t.Text.Contains("1 项需检查")))
                throw new InvalidOperationException("Uncertain usage or parser warnings are not displayed correctly.");
            await ShowAndCapture(window, directory, "dashboard-data-quality");
            var compactEvents = Enumerable.Range(0, 5).Select(i => UsageEvent.Create("compact-" + i, Providers.Codex,
                "compact-model-" + i, now.AddMinutes(-i), "compact", 1000 * (i + 1), 0, 0, 10)).Concat(new[]
                {
                    UsageEvent.Create("compact-claude", Providers.Claude, "sonnet", now.AddMinutes(-5), "claude", 900000, 0, 0, 0),
                    UsageEvent.Create("compact-gemini", Providers.Antigravity, "gemini", now.AddMinutes(-6), "gemini", 800000, 0, 0, 0),
                    UsageEvent.Create("compact-custom", Providers.Custom, "custom", now.AddMinutes(-7), "custom", 700000, 0, 0, 0),
                    UsageEvent.Create("compact-cursor", "cursor", "cursor", now.AddMinutes(-8), "cursor", 600000, 0, 0, 0)
                }).ToArray();
            var compactScan = new ScanResult(compactEvents, [quota with { Primary = new(29, 300, null) }], sources);
            window.SetSourcesExpanded(false);
            RenderDashboard(Aggregation.Build(compactScan, TimeWindow.Today, now), compactScan, models);
            if (Descendants<Border>(window).Count(b => b.Name == "ProviderCard") != 3)
                throw new InvalidOperationException("Compact product limit failed.");
            VerifyQuotaStatus(window, "余量未知", Ui.Muted);
            if (Descendants<Border>(window).Any(b => b.Name == "QuotaRemainingFill"))
                throw new InvalidOperationException("A missing reset time was shown as a confirmed balance.");
            var compactDetails = Descendants<StackPanel>(window).First(p => p.Name == "ModelDetails");
            if (compactDetails.Children.Count != 3
                || Descendants<TextBlock>(compactDetails).Any(t => t.Text == "compact-model-3" || t.Text == "compact-model-4")
                || !Descendants<TextBlock>(compactDetails).Any(t => t.Text == "compact-model-0"))
                throw new InvalidOperationException("Compact models are not the latest three.");
            if (compactDetails.Visibility != Visibility.Visible)
                Descendants<Button>(window).Single(b => Equals(b.Content, "最近 3 个模型  +"))
                    .RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            await ShowAndCapture(window, directory, "dashboard-latest-three");
            RenderDashboard(Aggregation.Build(empty, TimeWindow.Today, now), empty, models);
            if (!Descendants<TextBlock>(window).Any(t => t.Text == "等待第一条用量记录")
                || Descendants<TextBlock>(window).Any(t => t.Text.StartsWith("0 条记录时间未知") && t.Visibility == Visibility.Visible))
                throw new InvalidOperationException("Data-quality notice or empty state did not clear on refresh.");
        }
        finally { window.AllowClose = true; window.Close(); }
        Settings? saved = null;
        var settings = new SettingsWindow(new Settings { StartWithWindows = true, ClaudeDirectory = sources[1].Path,
            CodexDirectory = sources[0].Path, AntigravityDirectory = sources[2].Path, CustomEventsFile = sources[3].Path },
            candidate => { saved = candidate; return "测试模式：未写入设置"; });
        try
        {
            await ShowAndCapture(settings, directory, "settings");
            CaptureViewport(settings, directory, "settings-wide-1920", new Size(1920, 1080));
            Ui.ToggleMaximize(settings);
            await ShowAndCapture(settings, directory, "settings-maximized");
            if (settings.WindowState != WindowState.Maximized) throw new InvalidOperationException("Settings did not maximize.");
            Ui.ToggleMaximize(settings);
            var sourceToggle = Descendants<CheckBox>(settings).Single(c => Equals(c.ToolTip, "启用 Claude Code"));
            var sourcePath = Descendants<TextBox>(settings).Single(t => System.Windows.Automation.AutomationProperties.GetName(t) == "Claude Code");
            sourceToggle.IsChecked = false;
            if (sourcePath.IsEnabled) throw new InvalidOperationException("Disabled source path remains editable.");
            var originalPath = sourcePath.Text;
            settings.Width = 460;
            await ShowAndCapture(settings, directory, "settings-source-disabled");
            Descendants<RadioButton>(settings).Single(r => Equals(r.Content, "运行偏好")).IsChecked = true;
            await ShowAndCapture(settings, directory, "settings-preferences");
            var quotaNotifications = Descendants<CheckBox>(settings).Single(c => Equals(c.ToolTip, "低额度系统通知"));
            if (quotaNotifications.IsChecked != false) throw new InvalidOperationException("Quota notifications should default to off.");
            quotaNotifications.IsChecked = true;
            var tokenLimit = Descendants<TextBox>(settings).Single(t => System.Windows.Automation.AutomationProperties.GetName(t) == "Token 阈值（整数）");
            var costLimit = Descendants<TextBox>(settings).Single(t => System.Windows.Automation.AutomationProperties.GetName(t) == "等效费用阈值（USD）");
            var save = Descendants<Button>(settings).Single(b => Equals(b.Content, "保存设置"));
            tokenLimit.Text = "-1";
            save.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (saved is not null) throw new InvalidOperationException("Negative alert threshold was accepted.");
            tokenLimit.Text = "500000"; costLimit.Text = "0";
            Descendants<RadioButton>(settings).Single(r => Equals(r.Content, "数据源")).IsChecked = true;
            if (sourcePath.Text != originalPath || sourceToggle.IsChecked != false || tokenLimit.Text != "500000")
                throw new InvalidOperationException("Settings tab switch lost unsaved edits.");
            save.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (saved is not { EnableClaude: false, BurnRateTokens: 500000, BurnRateUSD: 0, EnableQuotaNotifications: true }
                || saved.ClaudeDirectory != originalPath)
                throw new InvalidOperationException("Source and notification preferences did not reach the save callback.");
            Descendants<RadioButton>(settings).Single(r => Equals(r.Content, "运行偏好")).IsChecked = true;
            Descendants<Button>(settings).Single(b => Equals(b.Content, "恢复默认阈值"))
                .RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            save.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (saved is not { BurnRateTokens: 250000, BurnRateUSD: 1.5 })
                throw new InvalidOperationException("Restoring default thresholds did not update the settings.");
            sourceToggle.IsChecked = true; sourcePath.Text = "relative";
            save.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (Descendants<RadioButton>(settings).Single(r => Equals(r.Content, "数据源")).IsChecked != true)
                throw new InvalidOperationException("Invalid source path did not direct the user to data sources.");
        }
        finally { settings.Close(); }
        await CaptureLedgerScenarios(directory);
        foreach (var warning in new[] { false, true })
        {
            using var icon = TrayIcon.CreateIcon(warning);
            using var bitmap = icon.ToBitmap();
            bitmap.Save(Path.Combine(directory, warning ? "tray-warning.png" : "tray-normal.png"), System.Drawing.Imaging.ImageFormat.Png);
        }
        File.WriteAllText(Path.Combine(directory, "README.txt"), $"TokenPulse {Ui.Version}. Actual WPF renders with synthetic data, exported at 96 and 144 DPI. Wide cases explicitly measure the same visual tree at 1920/2560/3840 pixel viewports; maximized cases exercise real WindowState.Maximized on the CI desktop. Bounded content widths and horizontal centering are asserted for every capture. Maximize/restore and reopen-while-maximized are exercised. Ledger cases use isolated temporary JSON files and synthetic native Codex data, including empty, archived, unavailable, corrupt and narrow-window cases; temporary files are deleted afterward. These do not replace physical mixed-DPI monitor testing. No user logs or settings were read or written.");
    }
    private static async Task CaptureLedgerScenarios(string directory)
    {
        var temporary = Path.Combine(Path.GetTempPath(), "tokenpulse-ledger-ui-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(temporary);
        try
        {
            var now = DateTimeOffset.Parse("2026-10-21T15:41:03Z", System.Globalization.CultureInfo.InvariantCulture);
            var start = DateTimeOffset.Parse("2026-10-20T07:07:27Z", System.Globalization.CultureInfo.InvariantCulture);
            var end = start.AddDays(7);
            var first = UsageEvent.Create("ledger-a", Providers.Codex, "gpt-6.1-sol", start.AddHours(1), "native-a", 1000, 0, 9000, 100, 20);
            var second = UsageEvent.Create("ledger-b", Providers.Codex, "gpt-6-astra", now.AddHours(-1), "native-b", 2000, 500, 4000, 200, 30);
            var old = UsageEvent.Create("ledger-old", Providers.Codex, "history-model", start.AddDays(-6), "native-old", 1000, 0, 0, 100);
            var custom = UsageEvent.Create("custom-codex", Providers.Codex, "custom-not-native", now.AddMinutes(-1), "custom", 999_999, 0, 0, 0);
            SourceStatus ready = new(Providers.Codex, @"C:\Users\Example\.codex\sessions", SourceState.Ready, "合成原生来源已就绪");
            var scan = new ScanResult([first, second, old, custom], [], [ready])
            {
                NativeCodexEvents = [first, second, old],
                QuotaObservations = [new(start.AddHours(1), "secondary", 10080, end, 70, "team"),
                    new(now.AddHours(-2), "primary", 10080, end, 100, "team"),
                    new(start.AddHours(-1), "secondary", 10080, start, 95, "team"),
                    new(now.AddHours(-2), "primary", 300, now.AddHours(-1), 80, "team"),
                    new(now, "primary", 300, now.AddHours(4), 10, "team")]
            };
            var session = new QuotaLedgerSession(new QuotaLedgerStore(Path.Combine(temporary, "normal.json")));
            session.Update(scan, true, now);
            var window = new QuotaLedgerWindow(session);
            try
            {
                await ShowAndCapture(window, directory, "quota-ledger-current");
                if (!window.ShowInTaskbar || !Descendants<TextBlock>(window).Any(t => t.Text == "16.8K")
                    || !Descendants<TextBlock>(window).Any(t => t.Text == "0%")
                    || !Descendants<TextBlock>(window).Any(t => t.Text.StartsWith("首次观测 100%"))
                    || Descendants<TextBlock>(window).Any(t => t.IsVisible && t.Text == "近 30 天观测到的重置"))
                    throw new InvalidOperationException("Native ledger totals or quota observations are not displayed correctly.");
                VerifyQuotaStatus(window, "已用尽", Ui.Brush("#CB3746"));
                window.Width = 520; await ShowAndCapture(window, directory, "quota-ledger-narrow");
                CaptureViewport(window, directory, "quota-ledger-wide-1920", new Size(1920, 1080));
                window.Width = 880;
                Descendants<RadioButton>(window).Single(r => Equals(r.Content, "历史账本")).IsChecked = true;
                var cycles = Descendants<ComboBox>(window).Single(); cycles.SelectedIndex = 1;
                await ShowAndCapture(window, directory, "quota-ledger-history");
                if (!Descendants<TextBlock>(window).Any(t => t.Text == "历史归档快照")
                    || !Descendants<TextBlock>(window).Any(t => t.Text == "末次观测周配额 · 已用")
                    || Descendants<Border>(window).Any(b => b.Name == "QuotaStatusDot"))
                    throw new InvalidOperationException("Archived ledger cycle could not be selected.");
                if (!Descendants<TextBlock>(window).Any(t => t.IsVisible && t.Text == "5 小时 1 次 · 周配额 1 次"))
                    throw new InvalidOperationException("Reset counts are absent or incorrect in ledger history.");
                window.Width = 520;
                await ShowAndCapture(window, directory, "quota-ledger-history-narrow");
                window.Width = 880;
                Descendants<RadioButton>(window).Single(r => Equals(r.Content, "自定义")).IsChecked = true;
                var from = Descendants<TextBox>(window).Single(t => System.Windows.Automation.AutomationProperties.GetName(t) == "开始本地时间");
                var to = Descendants<TextBox>(window).Single(t => System.Windows.Automation.AutomationProperties.GetName(t) == "结束本地时间 不包含");
                from.Text = TimeZoneInfo.ConvertTime(now.AddHours(-4), TimeZoneInfo.Local).ToString("yyyy-MM-dd HH:mm", System.Globalization.CultureInfo.InvariantCulture);
                to.Text = TimeZoneInfo.ConvertTime(now, TimeZoneInfo.Local).ToString("yyyy-MM-dd HH:mm", System.Globalization.CultureInfo.InvariantCulture);
                var generate = Descendants<Button>(window).Single(b => Equals(b.Content, "生成自定义快照"));
                generate.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
                for (var retry = 0; retry < 200 && !generate.IsEnabled; retry++) await Task.Delay(10);
                if (!generate.IsEnabled || !Descendants<TextBlock>(window).Any(t => t.Text == "自定义冻结快照"))
                    throw new InvalidOperationException("Custom local-time range did not generate its frozen report.");
                await ShowAndCapture(window, directory, "quota-ledger-custom");
                Descendants<RadioButton>(window).Single(r => Equals(r.Content, "当前周期")).IsChecked = true;
                var disabled = new ScanResult([], [], [ready with { State = SourceState.Disabled, Message = "已关闭 · 不扫描" }]);
                session.Update(disabled, false, now); window.Refresh();
                await ShowAndCapture(window, directory, "quota-ledger-source-disabled");
                if (Descendants<Button>(window).Single(b => Equals(b.Content, "导出 HTML 与 CSV")).IsEnabled
                    || !Descendants<TextBlock>(window).Any(t => t.Text.Contains("来源已关闭")))
                    throw new InvalidOperationException("Disabled native source left a current report export enabled.");
                session.Update(new([], [], [ready with { State = SourceState.Error, Message = "合成访问失败" }]), true, now);
                window.Refresh(); await ShowAndCapture(window, directory, "quota-ledger-source-error");

                session.Update(scan, true, now);
                window.Refresh();
                window.AdvanceQuotaClock(end);
                VerifyQuotaStatus(window, "待更新", Ui.Muted);
                if (Descendants<Button>(window).Single(b => Equals(b.Content, "导出 HTML 与 CSV")).IsEnabled)
                    throw new InvalidOperationException("Expired current week can still be exported as current.");
                await ShowAndCapture(window, directory, "quota-ledger-waiting-after-reset");
                var fresh = new QuotaObservation(end.AddSeconds(1), "secondary", 10080, end.AddDays(7), 5, "team");
                session.Update(scan with { QuotaObservations = [.. scan.QuotaObservations, fresh] }, true, fresh.RecordedAtUtc);
                window.Refresh();
                VerifyQuotaStatus(window, "充足", Ui.Green);
                if (!Descendants<TextBlock>(window).Any(t => t.Text == "95%"))
                    throw new InvalidOperationException("New weekly observation did not restore the balance.");
                await ShowAndCapture(window, directory, "quota-ledger-new-cycle");
            }
            finally { window.Close(); }
            var emptySession = new QuotaLedgerSession(new QuotaLedgerStore(Path.Combine(temporary, "empty.json")));
            emptySession.Update(new([], [], [ready]), true, now);
            var emptyWindow = new QuotaLedgerWindow(emptySession);
            try
            {
                await ShowAndCapture(emptyWindow, directory, "quota-ledger-empty");
                VerifyQuotaStatus(emptyWindow, "余量未知", Ui.Muted);
                if (Descendants<TextBlock>(emptyWindow).Any(t => t.Text == "0%")
                    || !Descendants<TextBlock>(emptyWindow).Any(t => t.Text == "当前周配额尚无可靠记录"))
                    throw new InvalidOperationException("Missing weekly quota was presented as zero percent.");
                Descendants<RadioButton>(emptyWindow).Single(r => Equals(r.Content, "历史账本")).IsChecked = true;
                if (!Descendants<TextBlock>(emptyWindow).Any(t => t.IsVisible && t.Text == "5 小时 暂无记录 · 周配额 暂无记录"))
                    throw new InvalidOperationException("Missing quota history was presented as a zero count.");
            }
            finally { emptyWindow.Close(); }
            var corruptPath = Path.Combine(temporary, "corrupt.json"); const string damaged = "{ invalid ledger";
            File.WriteAllText(corruptPath, damaged);
            var corruptSession = new QuotaLedgerSession(new QuotaLedgerStore(corruptPath));
            corruptSession.Update(scan, true, now);
            var corruptWindow = new QuotaLedgerWindow(corruptSession);
            try
            {
                await ShowAndCapture(corruptWindow, directory, "quota-ledger-corrupt");
                if (Descendants<Button>(corruptWindow).Single(b => Equals(b.Content, "清空已结束历史")).IsEnabled
                    || !Descendants<Button>(corruptWindow).Single(b => Equals(b.Content, "从现存日志重建")).IsEnabled
                    || File.ReadAllText(corruptPath) != damaged)
                    throw new InvalidOperationException("Corrupt ledger was overwritten or recovery controls are invalid.");
            }
            finally { corruptWindow.Close(); }
        }
        finally { Directory.Delete(temporary, recursive: true); }
    }
    private static async Task CaptureAntigravityAsync(string directory, DateTimeOffset now)
    {
        AntigravityQuota.Row[] rows = [
            new("gemini-5h", 20, now.AddHours(2).ToUnixTimeSeconds()),
            new("gemini-weekly", 82, now.AddDays(3).ToUnixTimeSeconds())
        ];
        VerifyAntigravityTrayToggle(rows);
        var quota = new AntigravityQuota(1, now.ToUnixTimeSeconds(), "abcd1234", rows);
        var dashboardOpened = false;
        var popup = new AntigravityQuotaWindow(() => dashboardOpened = true);
        try
        {
            popup.UpdateQuota(quota, rows);
            popup.OpenNearTray();
            await ShowAndCapture(popup, directory, "antigravity-quota-details");
            VerifyQuotaStatus(popup, "剩余 20%", Ui.Brush("#CB3746"));
            VerifyQuotaStatus(popup, "剩余 82%", Ui.Green);
            if (!Descendants<TextBlock>(popup).Any(t => t.Text == $"重置 {rows[1].ResetsAt.LocalDateTime:g}"))
                throw new InvalidOperationException("Antigravity details did not show the reset time.");
            popup.UpdateQuota(quota, [rows[1]]);
            VerifyQuotaStatus(popup, "待更新", Ui.Muted);
            Descendants<Button>(popup).Single(b => Equals(b.Content, "打开总览"))
                .RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (popup.IsVisible || !dashboardOpened)
                throw new InvalidOperationException("The Antigravity popup did not pass control to the dashboard.");
        }
        finally { if (popup.IsVisible) popup.Close(); }

        var empty = new AntigravityQuotaWindow(() => { });
        try
        {
            empty.UpdateQuota(null, []);
            empty.OpenNearTray();
            await ShowAndCapture(empty, directory, "antigravity-quota-waiting");
            Descendants<Button>(empty).Single(b => Equals(b.ToolTip, "关闭"))
                .RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            if (empty.IsVisible) throw new InvalidOperationException("The Antigravity popup close button did not dismiss it.");
        }
        finally { if (empty.IsVisible) empty.Close(); }
    }

    private static void VerifyAntigravityTrayToggle(IReadOnlyList<AntigravityQuota.Row> rows)
    {
        var dashboardOpened = 0;
        var detailsOpened = 0;
        var writes = new List<bool>();
        var saveSucceeds = true;
        using var tray = new TrayIcon(() => dashboardOpened++, () => { }, () => { }, () => { }, null,
            () => detailsOpened++, true, visible =>
            {
                if (!saveSucceeds) return false;
                writes.Add(visible);
                return true;
            });
        tray.OpenPrimaryView();
        tray.UpdateAntigravityQuota(true, rows);
        tray.OpenPrimaryView();
        tray.ToggleAntigravityCapsule();
        tray.UpdateAntigravityQuota(true, rows);
        tray.OpenPrimaryView();
        saveSucceeds = false;
        tray.ToggleAntigravityCapsule();
        tray.OpenPrimaryView();
        saveSucceeds = true;
        tray.ToggleAntigravityCapsule();
        tray.OpenPrimaryView();
        if (dashboardOpened != 3 || detailsOpened != 2 || !writes.SequenceEqual([false, true]))
            throw new InvalidOperationException("The Antigravity tray toggle did not persist or route primary clicks correctly.");
    }

    private static void VerifyQuotaStatus(Window window, string text, SolidColorBrush expected)
    {
        var status = Descendants<TextBlock>(window).Single(t => t.Text == text);
        if (status.Parent is not StackPanel label
            || label.Children.OfType<Border>().SingleOrDefault(b => b.Name == "QuotaStatusDot")?.Background is not SolidColorBrush color
            || color.Color != expected.Color)
            throw new InvalidOperationException($"Quota status '{text}' is missing its expected color.");
    }

    private static async Task ShowAndCapture(Window window, string directory, string name)
    {
        if (!window.IsVisible) window.Show();
        await window.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
        window.UpdateLayout();
        var root = (FrameworkElement)window.Content;
        if (root.ActualWidth < 100 || root.ActualHeight < 100) throw new InvalidOperationException("Window did not lay out.");
        Save(root, directory, name);
    }
    private static void CaptureViewport(Window window, string directory, string name, Size size)
    {
        var root = (FrameworkElement)window.Content;
        window.Content = null;
        // ContentPresenter removes its old visual lazily. Flush that removal before
        // arranging offscreen, otherwise its previous window size wins at layout time.
        window.UpdateLayout();
        var host = new Border { Child = root, Width = size.Width, Height = size.Height };
        System.Windows.Documents.TextElement.SetFontFamily(host, window.FontFamily);
        System.Windows.Documents.TextElement.SetFontSize(host, window.FontSize);
        TextOptions.SetTextFormattingMode(host, TextFormattingMode.Display);
        try
        {
            host.Measure(size); host.Arrange(new Rect(size)); host.UpdateLayout();
            if (Math.Abs(root.ActualWidth - size.Width) > 1 || Math.Abs(root.ActualHeight - size.Height) > 1)
                throw new InvalidOperationException($"Viewport did not reach its requested size: {name}: {root.RenderSize}, expected {size}.");
            Save(root, directory, name);
        }
        finally
        {
            host.Child = null;
            window.Content = root; window.UpdateLayout();
        }
    }
    private static void Save(FrameworkElement root, string directory, string name)
    {
        var panel = Descendants<FrameworkElement>(root).Single(e =>
            e.Name is "DashboardContent" or "SettingsContent" or "QuotaLedgerContent" or "AntigravityQuotaContent");
        var bounds = panel.TransformToAncestor(root).TransformBounds(new Rect(panel.RenderSize));
        if (panel.ActualWidth > panel.MaxWidth + 1 || panel.ActualHeight > panel.MaxHeight + 1
            || Math.Abs((bounds.Left + bounds.Right) / 2 - root.ActualWidth / 2) > 2)
            throw new InvalidOperationException($"Content exceeded its bounds or lost centering: {name}, panel {bounds}, root {root.RenderSize}.");
        foreach (var scale in new[] { 1.0, 1.5 })
        {
            var visual = new DrawingVisual();
            using (var context = visual.RenderOpen())
                context.DrawRectangle(new VisualBrush(root), null, new Rect(0, 0, root.ActualWidth, root.ActualHeight));
            var bitmap = new RenderTargetBitmap((int)Math.Ceiling(root.ActualWidth * scale), (int)Math.Ceiling(root.ActualHeight * scale), 96 * scale, 96 * scale, PixelFormats.Pbgra32);
            bitmap.Render(visual);
            var encoder = new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using var file = File.Create(Path.Combine(directory, $"{name}-{(int)(scale * 100)}.png")); encoder.Save(file);
        }
    }
    private static IEnumerable<T> Descendants<T>(DependencyObject node) where T : DependencyObject
    {
        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(node); index++)
        {
            var child = VisualTreeHelper.GetChild(node, index);
            if (child is T value) yield return value;
            foreach (var descendant in Descendants<T>(child)) yield return descendant;
        }
    }
}
