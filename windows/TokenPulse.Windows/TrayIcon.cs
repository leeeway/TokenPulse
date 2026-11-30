using System.Drawing;
using System.Runtime.InteropServices;
using Forms = System.Windows.Forms;

namespace TokenPulse.Windows;

internal sealed class TrayIcon : IDisposable
{
    private readonly Forms.NotifyIcon notify;
    private readonly Forms.ContextMenuStrip menu = new();
    private readonly Forms.ToolStripMenuItem antigravityItem;
    private readonly Forms.ToolStripMenuItem antigravityCapsuleToggle;
    private readonly Action show;
    private readonly Action showAntigravity;
    private readonly Func<bool, bool> saveAntigravityCapsuleVisibility;
    private readonly Icon normal = CreateIcon(false);
    private readonly Icon warning = CreateIcon(true);
    private DashboardSnapshot? lastToday;
    private string? quotaSummary;
    private string? antigravitySummary;
    private bool quotaLow;
    private bool antigravityLow;
    private bool? warningShown;
    private string? displayedText;

    public TrayIcon(Action show, Action refresh, Action settings, Action exit, Action? ledger,
        Action showAntigravity, bool showAntigravityCapsule, Func<bool, bool> saveAntigravityCapsuleVisibility)
    {
        this.show = show;
        this.showAntigravity = showAntigravity;
        this.saveAntigravityCapsuleVisibility = saveAntigravityCapsuleVisibility;
        menu.Items.Add("打开面板", null, (_, _) => show());
        antigravityCapsuleToggle = new Forms.ToolStripMenuItem("显示 Antigravity 配额胶囊") { Checked = showAntigravityCapsule };
        antigravityCapsuleToggle.Click += (_, _) => ToggleAntigravityCapsule();
        menu.Items.Add(antigravityCapsuleToggle);
        antigravityItem = new Forms.ToolStripMenuItem("Antigravity 配额明细", null, (_, _) => showAntigravity()) { Available = false };
        menu.Items.Add(antigravityItem);
        menu.Items.Add("立即刷新", null, (_, _) => refresh());
        menu.Items.Add("设置", null, (_, _) => settings());
        if (ledger is not null) menu.Items.Add("Codex 配额账本与周报", null, (_, _) => ledger());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("退出", null, (_, _) => exit());
        // NotifyIcon handles the shell's TaskbarCreated message and restores itself after Explorer restarts.
        notify = new Forms.NotifyIcon { Icon = normal, Text = "TokenPulse · 正在读取本地日志", ContextMenuStrip = menu, Visible = true };
        notify.MouseClick += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left) OpenPrimaryView();
        };
    }

    private bool ShowsAntigravityCapsule => antigravityCapsuleToggle.Checked && antigravityItem.Available;

    internal void OpenPrimaryView()
    {
        if (ShowsAntigravityCapsule) showAntigravity();
        else show();
    }

    internal void ToggleAntigravityCapsule()
    {
        var visible = !antigravityCapsuleToggle.Checked;
        if (!saveAntigravityCapsuleVisibility(visible)) return;
        antigravityCapsuleToggle.Checked = visible;
        UpdateBadge();
    }
    public void Update(DashboardSnapshot today)
    {
        lastToday = today;
        UpdateBadge();
    }

    public void UpdateQuota(IReadOnlyList<QuotaObservation> observations, DateTimeOffset now)
    {
        var lowest = observations.Where(o => !o.IsExpired(now)).MinBy(o => o.RemainingPercent);
        quotaLow = lowest?.IsLow == true;
        quotaSummary = lowest is not null ? "Codex " + QuotaIndicator.Summary(lowest, now)
            : observations.Count > 0 ? "Codex 配额待更新" : null;
        UpdateBadge();
    }

    public void NotifyQuota(IReadOnlyList<QuotaObservation> observations, DateTimeOffset now)
    {
        var message = string.Join("\n", observations.Select(o => QuotaIndicator.Summary(o, now)));
        notify.ShowBalloonTip(5000, "Codex 配额提醒", message, Forms.ToolTipIcon.Warning);
    }

    public void UpdateAntigravityQuota(bool hasSource, IReadOnlyList<AntigravityQuota.Row> current)
    {
        antigravityItem.Available = hasSource;
        var lowest = current.MinBy(r => r.RemainingPercent);
        antigravityLow = lowest is { RemainingPercent: <= 20 };
        antigravitySummary = lowest is not null
            ? "AGY " + QuotaIndicator.FromUsage(100 - lowest.RemainingPercent).PercentText
            : hasSource ? "AGY 待更新" : null;
        UpdateBadge();
    }

    private void UpdateBadge()
    {
        var warns = quotaLow || (ShowsAntigravityCapsule && antigravityLow) || lastToday?.IsHighBurnRate == true;
        if (warningShown != warns)
        {
            notify.Icon = warns ? warning : normal;
            warningShown = warns;
        }
        var todayText = lastToday is { } today
            ? $"今日 {Formatting.Tokens(today.Totals.Total)} · {Formatting.Usd(today.Totals.Cost)}"
            : "正在读取本地日志";
        var text = quotaSummary is { } quota ? $"{quota} · {todayText}" : $"TokenPulse {Ui.Version} · {todayText}";
        if (ShowsAntigravityCapsule && antigravitySummary is { } antigravity) text = $"{antigravity} · {text}";
        var clipped = text.Length <= 63 ? text : text[..63];
        if (displayedText != clipped)
        {
            notify.Text = clipped;
            displayedText = clipped;
        }
    }
    internal static Icon CreateIcon(bool alert)
    {
        using var bitmap = new Bitmap(32, 32);
        using var graphics = Graphics.FromImage(bitmap);
        graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        using var background = new System.Drawing.Drawing2D.LinearGradientBrush(new Rectangle(0, 0, 32, 32),
            alert ? System.Drawing.Color.FromArgb(240, 165, 76) : System.Drawing.Color.FromArgb(153, 133, 237),
            alert ? System.Drawing.Color.FromArgb(209, 119, 39) : System.Drawing.Color.FromArgb(111, 91, 207), 60f);
        using var shape = new System.Drawing.Drawing2D.GraphicsPath();
        shape.AddArc(1, 1, 14, 14, 180, 90); shape.AddArc(17, 1, 14, 14, 270, 90);
        shape.AddArc(17, 17, 14, 14, 0, 90); shape.AddArc(1, 17, 14, 14, 90, 90); shape.CloseFigure();
        graphics.FillPath(background, shape);
        graphics.FillPolygon(System.Drawing.Brushes.White, new System.Drawing.Point[] { new(18, 5), new(9, 18), new(15, 18), new(13, 27), new(24, 13), new(18, 13) });
        var handle = bitmap.GetHicon();
        try { using var icon = Icon.FromHandle(handle); return (Icon)icon.Clone(); }
        finally { DestroyIcon(handle); }
    }
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyIcon(IntPtr handle);
    public void Dispose()
    {
        notify.Visible = false;
        notify.Dispose(); menu.Dispose(); normal.Dispose(); warning.Dispose();
    }
}
