namespace TokenPulse.Windows;

internal sealed class AntigravityQuotaDetails : StackPanel
{
    private AntigravityQuota? shown;
    private IReadOnlyList<AntigravityQuota.Row> active = [];

    public bool Update(AntigravityQuota? quota, IReadOnlyList<AntigravityQuota.Row> current)
    {
        var sameSnapshot = quota == shown || (quota is not null && shown is not null
            && quota.ObservedAt == shown.ObservedAt && quota.Account == shown.Account
            && quota.Rows.SequenceEqual(shown.Rows));
        if (sameSnapshot && current.SequenceEqual(active) && Children.Count != 0) return false;
        shown = quota;
        active = current;
        Children.Clear();

        if (quota is null)
        {
            Children.Add(Ui.Text("等待 Antigravity CLI 状态行同步。", 11, Ui.Muted));
            return true;
        }
        Children.Add(Ui.Text($"CLI 账号标记 {quota.Account ?? "未知"} · 同步于 {quota.RecordedAt.LocalDateTime:g}", 10, Ui.Muted));
        if (quota.Rows.Length == 0)
            Children.Add(Ui.Text("CLI 暂未返回可用配额。", 11, Ui.Muted));
        foreach (var row in quota.Rows)
        {
            Ui.Gap(this, 8);
            var status = QuotaIndicator.FromUsage(100 - row.RemainingPercent, !current.Contains(row));
            var label = Ui.Columns(new(1, GridUnitType.Star), GridLength.Auto);
            var bucket = Ui.Text(row.Label, 11, Ui.Ink, FontWeights.Medium);
            bucket.Margin = new Thickness(0, 0, 8, 0);
            Ui.Put(label, bucket, 0);
            Ui.Put(label, status.StatusLabel(status.PercentText is { } remaining ? "剩余 " + remaining : status.Status), 1);
            Children.Add(label);
            Children.Add(Ui.Text($"重置 {row.ResetsAt.LocalDateTime:g}", 10, Ui.Muted));
        }
        return true;
    }
}

internal sealed class AntigravityQuotaWindow : Window
{
    private readonly AntigravityQuotaDetails details = new();

    public AntigravityQuotaWindow(Action openDashboard)
    {
        Title = "Antigravity 配额";
        Width = 340;
        SizeToContent = SizeToContent.Height;
        ShowInTaskbar = false;
        Ui.ConfigureWindow(this);
        ResizeMode = ResizeMode.NoResize;

        var body = new StackPanel { Name = "AntigravityQuotaContent", Margin = new Thickness(14) };
        var header = Ui.Columns(new GridLength(1, GridUnitType.Star), GridLength.Auto);
        Ui.Put(header, Ui.Text(Title, 15, Ui.Ink, FontWeights.SemiBold), 0);
        Ui.Put(header, Ui.IconButton("\uE711", "关闭", Close), 1);
        body.Children.Add(header);
        Ui.Gap(body, 6);
        body.Children.Add(new ScrollViewer { Content = details, MaxHeight = 264, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        Ui.Gap(body, 12);
        var overview = Ui.Button("打开总览", () =>
        {
            Close();
            openDashboard();
        });
        overview.HorizontalAlignment = HorizontalAlignment.Right;
        body.Children.Add(overview);
        Content = Ui.Shell(body);
        Deactivated += DismissWhenInactive;
        Closing += (_, _) => Deactivated -= DismissWhenInactive;
    }

    public void UpdateQuota(AntigravityQuota? quota, IReadOnlyList<AntigravityQuota.Row> current) => details.Update(quota, current);

    public void OpenNearTray()
    {
        if (!IsVisible)
        {
            Show();
            Ui.PositionNearTray(this);
        }
        Activate();
    }

    private void DismissWhenInactive(object? sender, EventArgs e) => Close();
}
