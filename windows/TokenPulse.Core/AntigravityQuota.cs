using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace TokenPulse.Core;

/// A local snapshot supplied by the opt-in Antigravity CLI status line.
public sealed record AntigravityQuota(int Version, long ObservedAt, string? Account, AntigravityQuota.Row[] Rows)
{
    public sealed record Row(string Bucket, double RemainingPercent, long ResetAt)
    {
        public DateTimeOffset ResetsAt => DateTimeOffset.FromUnixTimeSeconds(ResetAt);
        public string Label
        {
            get
            {
                var name = Bucket.ToLowerInvariant().Replace('_', '-');
                foreach (var (suffix, window) in new[] { ("weekly", "周"), ("five-hour", "5 小时"), ("5-hour", "5 小时"), ("5h", "5 小时") })
                    if (name.EndsWith("-" + suffix, StringComparison.Ordinal))
                        return Bucket[..^(suffix.Length + 1)] + " · " + window;
                return Bucket;
            }
        }
    }

    public const int MaxPayloadBytes = 128 * 1024;
    private const int MaxRows = 16;
    private const long MaxEpoch = 253402300799;
    private const FileShare SnapshotShare = FileShare.ReadWrite | FileShare.Delete;
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { IgnoreReadOnlyProperties = true };

    public static string Location => Path.Combine(
        Environment.GetEnvironmentVariable("LOCALAPPDATA") ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "TokenPulse", "antigravity-quota.json");
    public DateTimeOffset RecordedAt => DateTimeOffset.FromUnixTimeSeconds(ObservedAt);

    public bool IsCurrent(Row row, DateTimeOffset now) =>
        (now - RecordedAt).TotalSeconds is >= -5 and < 300 && now < row.ResetsAt;

    public static AntigravityQuota? ParseStatusLine(ReadOnlyMemory<byte> data, DateTimeOffset now)
    {
        if (data.Length > MaxPayloadBytes) return null;
        try
        {
            using var doc = JsonDocument.Parse(data);
            var root = doc.RootElement;
            if (LogParser.Text(root, "product") != "antigravity") return null;
            var quota = LogParser.Field(root, "quota");
            var rows = new List<Row>();
            if (quota.ValueKind == JsonValueKind.Object)
            {
                foreach (var key in quota.EnumerateObject().Select(p => p.Name).Distinct().Order(StringComparer.Ordinal))
                {
                    var fields = LogParser.Field(quota, key);
                    var fraction = LogParser.Field(fields, "remaining_fraction");
                    var reset = LogParser.Text(fields, "reset_time");
                    if (!ValidBucket(key) || LogParser.Field(fields, "disabled").ValueKind == JsonValueKind.True
                        || fraction.ValueKind != JsonValueKind.Number || !fraction.TryGetDouble(out var value)
                        || !(value >= 0 && value <= 1) || !TryGetReset(reset, out var epoch)) continue;
                    rows.Add(new(key, value * 100, epoch));
                    if (rows.Count == MaxRows) break;
                }
            }
            var email = LogParser.Text(root, "email")?.Trim().ToLowerInvariant();
            var account = string.IsNullOrEmpty(email) ? null :
                Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(email)).AsSpan(0, 4)).ToLowerInvariant();
            return new(1, now.ToUnixTimeSeconds(), account, [.. rows]);
        }
        catch (JsonException) { return null; }
    }

    public static AntigravityQuota? Load(string? path = null)
    {
        try
        {
            using var stream = new FileStream(path ?? Location, FileMode.Open, FileAccess.Read, SnapshotShare);
            return Decode(stream);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return null; }
    }

    private static AntigravityQuota? Decode(FileStream stream)
    {
        try
        {
            if (stream.Length > MaxPayloadBytes) return null;
            var snapshot = JsonSerializer.Deserialize<AntigravityQuota>(stream, JsonOptions);
            return snapshot is { Version: 1, ObservedAt: >= 1 and <= MaxEpoch, Rows.Length: <= MaxRows }
                && (snapshot.Account is null || snapshot.Account.Length == 8 && snapshot.Account.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f'))
                && snapshot.Rows.All(r => r is { Bucket: not null, RemainingPercent: >= 0 and <= 100, ResetAt: >= 1 and <= MaxEpoch } && ValidBucket(r.Bucket))
                && snapshot.Rows.DistinctBy(r => r.Bucket).Count() == snapshot.Rows.Length ? snapshot : null;
        }
        catch (JsonException) { return null; }
    }

    /// <summary>Serial refreshes of one snapshot, reusing the decoded value while file metadata is unchanged.</summary>
    public sealed class SnapshotReader(string? path = null)
    {
        private readonly record struct Stamp(WindowsFileMetadata.Identity Identity, WindowsFileMetadata.Times Times, long Size);
        private Stamp? previous;
        private AntigravityQuota? cached;

        public AntigravityQuota? Read()
        {
            try
            {
                // Probe and decode from the same open file so an atomic
                // replacement cannot associate an old snapshot with a new ID.
                using var handle = File.OpenHandle(path ?? Location, FileMode.Open, FileAccess.Read, SnapshotShare);
                var identity = WindowsFileMetadata.GetIdentity(handle);
                var times = WindowsFileMetadata.GetTimes(handle);
                Stamp? current = identity is { } id && times is { } timestamps
                    ? new Stamp(id, timestamps, RandomAccess.GetLength(handle)) : null;
                if (current.HasValue && current == previous) return cached;

                using var stream = new FileStream(handle, FileAccess.Read);
                cached = Decode(stream);
                previous = current;
                return cached;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                previous = null;
                cached = null;
                return null;
            }
        }
    }

    public void Save(string? path = null)
    {
        path = Path.GetFullPath(path ?? Location);
        var lockPath = OperatingSystem.IsWindows() ? path.ToUpperInvariant() : path;
        var lockKey = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(lockPath)));
        // Status-line callbacks can arrive from separate CLI processes.
        using var writer = new Mutex(false, "TokenPulse.AntigravityQuota." + lockKey);
        try
        {
            if (!writer.WaitOne(TimeSpan.FromSeconds(1))) throw new IOException("Antigravity quota cache is busy.");
        }
        catch (AbandonedMutexException) { /* This process now owns the mutex. */ }
        try
        {
            var previous = Load(path);
            if (previous is not null && ObservedAt < previous.ObservedAt) return;
            if (Account is null && previous?.Account is not null) return;
            if (Rows.Length == 0 && (Account is null || previous?.Account == Account)) return;
            if (previous is not null && previous.Account == Account && previous.Rows.SequenceEqual(Rows)
                && ObservedAt - previous.ObservedAt < 60) return;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(this, JsonOptions));
                File.Move(temporary, path, overwrite: true);
            }
            finally { File.Delete(temporary); }
        }
        finally { writer.ReleaseMutex(); }
    }

    public string StatusLine(DateTimeOffset now)
    {
        var current = Rows.Where(r => IsCurrent(r, now)).Take(3).Select(r => $"{r.Label} {r.RemainingPercent:0.#}%").ToArray();
        return current.Length == 0 ? "TokenPulse · 配额待更新" : "TokenPulse · " + string.Join(" · ", current);
    }

    private static bool ValidBucket(string value) => value.Length is >= 1 and <= 48
        && value.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_');

    private static bool TryGetReset(string? value, out long epoch)
    {
        epoch = 0;
        if (value is not { Length: >= 20 } || value[10] != 'T' || !(value.EndsWith('Z') || value[^6] is '+' or '-')
            || !DateTimeOffset.TryParse(value, CultureInfo.InvariantCulture, DateTimeStyles.None, out var reset)) return false;
        epoch = reset.ToUnixTimeSeconds();
        return epoch > 0;
    }
}
