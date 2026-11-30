using System.Text.Json;

namespace TokenPulse.Core;

public sealed record Settings
{
    private static string Home => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    public string ClaudeDirectory { get; init; } = Path.Combine(Home, ".claude", "projects");
    public string CodexDirectory { get; init; } = Path.Combine(Home, ".codex", "sessions");
    public string AntigravityDirectory { get; init; } = Path.Combine(Home, ".gemini", "antigravity", "brain");
    public string CustomEventsFile { get; init; } = Path.Combine(Home, ".tokenpulse", "custom_events.jsonl");
    public bool StartWithWindows { get; init; }
    public bool EnableOllama { get; init; } = true;
    public bool EnableQuotaNotifications { get; init; }
    public bool EnableClaude { get; init; } = true;
    public bool EnableCodex { get; init; } = true;
    public bool EnableAntigravity { get; init; } = true;
    public bool EnableCustom { get; init; } = true;
    public long BurnRateTokens { get; init; } = 250_000;
    public double BurnRateUSD { get; init; } = 1.50;

    public IEnumerable<LogSource> LogSources() =>
    [
        new(Providers.Claude, ClaudeDirectory ?? "", false, EnableClaude),
        new(Providers.Codex, CodexDirectory ?? "", false, EnableCodex),
        new(Providers.Antigravity, AntigravityDirectory ?? "", false, EnableAntigravity),
        new(Providers.Custom, CustomEventsFile ?? "", true, EnableCustom)
    ];

    public BurnRateThresholds AlertThresholds() => new(BurnRateTokens, BurnRateUSD);

    public void Validate()
    {
        AlertThresholds().Validate();
        foreach (var source in LogSources().Where(s => s.Enabled))
        {
            var path = source.Path;
            if (string.IsNullOrWhiteSpace(path) || !Path.IsPathFullyQualified(path) || path.IndexOfAny(Path.GetInvalidPathChars()) >= 0)
                throw new ArgumentException($"{Providers.Name(source.Provider)}：请填写完整的绝对路径；目录可以暂时不存在。");
            _ = Path.GetFullPath(path);
        }
    }
}

public sealed record LogSource(string Provider, string Path, bool SingleFile, bool Enabled);

public sealed class SettingsStore(string? filePath = null)
{
    public string FilePath { get; } = filePath ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TokenPulse", "settings.json");
    private string CapsulePreferencePath => Path.Combine(Path.GetDirectoryName(FilePath)!, "antigravity-capsule.json");
    public (Settings Settings, string? Warning) Load()
    {
        try
        {
            var settings = JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? throw new JsonException("配置为空");
            settings.Validate();
            return (settings, null);
        }
        catch (FileNotFoundException) { return (new(), null); }
        catch (DirectoryNotFoundException) { return (new(), null); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
        {
            return (new(), "设置读取失败，已临时使用默认设置：" + ex.Message);
        }
    }
    public void Save(Settings settings)
    {
        settings.Validate();
        WriteAtomically(FilePath, JsonSerializer.Serialize(settings, new JsonSerializerOptions { WriteIndented = true }));
    }

    public (bool Visible, string? Warning) LoadAntigravityCapsuleVisibility()
    {
        try { return (JsonSerializer.Deserialize<bool>(File.ReadAllText(CapsulePreferencePath)), null); }
        catch (FileNotFoundException) { return (true, null); }
        catch (DirectoryNotFoundException) { return (true, null); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            return (true, "Antigravity 胶囊设置读取失败：" + ex.Message);
        }
    }

    public void SaveAntigravityCapsuleVisibility(bool visible) =>
        WriteAtomically(CapsulePreferencePath, JsonSerializer.Serialize(visible));

    private static void WriteAtomically(string path, string contents)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = path + ".tmp";
        try
        {
            File.WriteAllText(temporary, contents);
            File.Move(temporary, path, true);
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
}
