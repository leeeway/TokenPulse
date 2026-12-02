import CoreFoundation
import CryptoKit
import Darwin
import Foundation

/// A local snapshot supplied by the opt-in Antigravity CLI status line.
public struct AntigravityQuota: Codable, Equatable, Sendable {
    public enum Window: String, Sendable {
        case fiveHours, weekly

        fileprivate var suffixes: [String] {
            switch self {
            case .fiveHours: ["five-hour", "5-hour", "5h"]
            case .weekly: ["weekly", "week", "7d"]
            }
        }

        public var shortLabel: String { self == .fiveHours ? "5h" : "周" }
        fileprivate var detailLabel: String { self == .fiveHours ? "5 小时" : "周" }
    }

    public struct Row: Codable, Equatable, Sendable {
        public let bucket: String
        public let remainingPercent: Double
        fileprivate let resetAt: Int64

        public var resetsAt: Date { Date(timeIntervalSince1970: TimeInterval(resetAt)) }
        private var windowMatch: (Window, String)? {
            let name = bucket.lowercased().replacingOccurrences(of: "_", with: "-")
            for window in [Window.fiveHours, .weekly] {
                for suffix in window.suffixes {
                    if name == suffix { return (window, "") }
                    if name.hasSuffix("-" + suffix) {
                        return (window, String(bucket.dropLast(suffix.count + 1)))
                    }
                }
            }
            return nil
        }

        public var window: Window? { windowMatch?.0 }
        public var label: String {
            guard let (window, pool) = windowMatch else { return bucket }
            return pool.isEmpty ? window.detailLabel : pool + " · " + window.detailLabel
        }
    }

    public static let maxPayloadBytes = 128 * 1024
    private static let maxRows = 16
    private static let freshness: TimeInterval = 300
    private let version: Int
    private let observedAt: Int64
    public let account: String?
    public let rows: [Row]

    public var recordedAt: Date { Date(timeIntervalSince1970: TimeInterval(observedAt)) }
    public var freshUntil: Date { recordedAt.addingTimeInterval(Self.freshness) }
    public static var location: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TokenPulse/antigravity-quota.json")
    }

    public func isCurrent(_ row: Row, at now: Date) -> Bool {
        now < freshUntil && isBeforeRecordedReset(row, at: now)
    }

    public func isBeforeRecordedReset(_ row: Row, at now: Date) -> Bool {
        now.timeIntervalSince(recordedAt) >= -5 && now < row.resetsAt
    }

    public static func parseStatusLine(_ data: Data, now: Date) -> Self? {
        guard data.count <= maxPayloadBytes,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root["product"] as? String == "antigravity" else { return nil }
        let buckets = (root["quota"] as? [String: Any]) ?? [:]
        let rows: [Row] = buckets.keys.sorted().compactMap { key in
            guard validBucket(key), let fields = buckets[key] as? [String: Any],
                  (fields["disabled"] as? Bool) != true,
                  let fraction = fields["remaining_fraction"] as? NSNumber,
                  CFGetTypeID(fraction) != CFBooleanGetTypeID(), (0...1).contains(fraction.doubleValue),
                  let reset = LogDateParser.parse(fields["reset_time"] as? String),
                  reset.timeIntervalSince1970 >= 1 else { return nil }
            return Row(bucket: key, remainingPercent: fraction.doubleValue * 100, resetAt: Int64(reset.timeIntervalSince1970))
        }
        let email = (root["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let account = email.flatMap { value in
            value.isEmpty ? nil : SHA256.hash(data: Data(value.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        }
        return Self(version: 1, observedAt: Int64(now.timeIntervalSince1970), account: account, rows: Array(rows.prefix(maxRows)))
    }

    public static func load(from url: URL = location) -> Self? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: maxPayloadBytes + 1), data.count <= maxPayloadBytes,
              let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.version == 1, (1...253_402_300_799).contains(snapshot.observedAt),
              snapshot.rows.count <= maxRows,
              Set(snapshot.rows.map(\.bucket)).count == snapshot.rows.count,
              snapshot.account.map({ $0.utf8.count == 8 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }) ?? true,
              snapshot.rows.allSatisfy({ validBucket($0.bucket) && (0...100).contains($0.remainingPercent)
                  && (1...253_402_300_799).contains($0.resetAt) }) else { return nil }
        return snapshot
    }

    public func save(to url: URL = location) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // CLI sessions can run the status-line helper in separate processes.
        // Serialize the account decision together with the atomic replacement.
        let lock = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(S_IRUSR | S_IWUSR))
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let previous = Self.load(from: url)
        if let previous, observedAt < previous.observedAt { return }
        // Missing account metadata cannot displace an identified account.
        if account == nil, previous?.account != nil { return }
        // Empty callbacks can occur during startup. Only a confirmed account
        // change should clear another account's balances before new rows arrive.
        if rows.isEmpty, account == nil || previous?.account == account { return }
        if let previous, previous.account == account, previous.rows == rows,
           observedAt - previous.observedAt < 60 { return }
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    public func statusLine(at now: Date) -> String {
        let current = rows.filter { isCurrent($0, at: now) }.prefix(3)
        guard !current.isEmpty else { return "TokenPulse · 配额待更新" }
        return "TokenPulse · " + current.map {
            "\($0.label) \(($0.remainingPercent / 100).formatted(.percent.precision(.fractionLength(0...1))))"
        }.joined(separator: " · ")
    }

    private static func validBucket(_ value: String) -> Bool {
        (1...48).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
