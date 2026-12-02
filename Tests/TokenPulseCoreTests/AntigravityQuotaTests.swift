import Foundation
import Testing
@testable import TokenPulseCore

struct AntigravityQuotaTests {
    @Test("Status line keeps percentage buckets, distinguishes resets and excludes unrelated fields")
    func parseStatusLine() throws {
        let now = try #require(LogDateParser.parse("2026-11-30T10:00:00Z"))
        let sample = Data("""
        {"product":"antigravity","email":"sample@example.invalid","cwd":"/private/project","session_id":"secret-session",
         "quota":{
          "gemini-weekly":{"remaining_fraction":0.8,"reset_time":"2026-12-02T10:00:00Z"},
          "gemini-5h":{"remaining_fraction":0.2,"reset_time":"2026-11-30T18:02:00+08:00"},
          "claude-weekly":{"remaining_fraction":0,"reset_time":"2026-12-02T10:00:00Z"},
          "credits":{"remaining_amount":400,"reset_time":"2026-12-02T10:00:00Z"},
          "boolean":{"remaining_fraction":true,"reset_time":"2026-12-02T10:00:00Z"},
          "disabled":{"remaining_fraction":0.3,"reset_time":"2026-12-02T10:00:00Z","disabled":true},
          "no-reset":{"remaining_fraction":0.3},"fraction-outside":{"remaining_fraction":42,"reset_time":"2026-12-02T10:00:00Z"}
         }}
        """.utf8)
        let quota = try #require(AntigravityQuota.parseStatusLine(sample, now: now))
        #expect(quota.rows.map(\.label) == ["claude · 周", "gemini · 5 小时", "gemini · 周"])
        #expect(quota.rows.map(\.remainingPercent) == [0, 20, 80])
        #expect(quota.rows.allSatisfy { quota.isCurrent($0, at: now) })
        #expect(!quota.isCurrent(quota.rows[1], at: now.addingTimeInterval(120)))
        #expect(quota.isCurrent(quota.rows[2], at: now.addingTimeInterval(299)))
        #expect(!quota.isCurrent(quota.rows[2], at: now.addingTimeInterval(300)))
        #expect(quota.statusLine(at: now.addingTimeInterval(300)).contains("待更新"))
        #expect(quota.account?.count == 8)
        let stored = String(decoding: try JSONEncoder().encode(quota), as: UTF8.self)
        for text in ["sample@", "/private/project", "secret-session", "remaining_amount"] { #expect(!stored.contains(text)) }
        #expect(AntigravityQuota.parseStatusLine(Data(#"{"quota":{}}"#.utf8), now: now) == nil)
        #expect(AntigravityQuota.parseStatusLine(Data(repeating: 32, count: AntigravityQuota.maxPayloadBytes + 1), now: now) == nil)
    }

    @Test("Unchanged status line writes are throttled, account switches replace the snapshot")
    func snapshotStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("antigravity-quota.json")
        let now = try #require(LogDateParser.parse("2026-11-30T10:00:00Z"))
        let original = Data(#"{"product":"antigravity","email":"a@example.invalid","quota":{"gemini-weekly":{"remaining_fraction":0.2,"reset_time":"2026-12-02T10:00:00Z"}}}"#.utf8)
        let next = Data(#"{"product":"antigravity","email":"b@example.invalid","quota":{}}"#.utf8)
        let first = try #require(AntigravityQuota.parseStatusLine(original, now: now))
        try first.save(to: path)
        try #require(AntigravityQuota.parseStatusLine(original, now: now.addingTimeInterval(59))).save(to: path)
        #expect(AntigravityQuota.load(from: path) == first)
        let updated = try #require(AntigravityQuota.parseStatusLine(original, now: now.addingTimeInterval(60)))
        try updated.save(to: path)
        #expect(AntigravityQuota.load(from: path) == updated)
        let switched = try #require(AntigravityQuota.parseStatusLine(next, now: now.addingTimeInterval(61)))
        try switched.save(to: path)
        #expect(switched.account != first.account)
        #expect(AntigravityQuota.load(from: path) == switched)
        #expect(switched.rows.isEmpty)
        try Data(#"{"version":1,"rows":[]}"#.utf8).write(to: path)
        #expect(AntigravityQuota.load(from: path) == nil)
    }

    @Test func emptyCallbacksPreserveBalancesAndAccountChangesStayIsolated() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("antigravity-quota.json")
        let now = try #require(LogDateParser.parse("2026-11-30T10:00:00Z"))
        let rows = #""quota":{"gemini-weekly":{"remaining_fraction":0.2,"reset_time":"2026-12-02T10:00:00Z"}}"#
        func snapshot(_ fields: String, at offset: TimeInterval) throws -> AntigravityQuota {
            let payload = Data(("{\"product\":\"antigravity\"," + fields + "}").utf8)
            return try #require(AntigravityQuota.parseStatusLine(payload, now: now.addingTimeInterval(offset)))
        }
        let anonymous = try snapshot(rows, at: 0)
        let startup = try snapshot(#""agent_state":"initializing""#, at: 2)
        try startup.save(to: path)
        #expect(AntigravityQuota.load(from: path) == nil)
        try anonymous.save(to: path)
        #expect(AntigravityQuota.load(from: path) == anonymous)

        let first = try snapshot(#""email":"a@example.invalid","# + rows, at: 3)
        try first.save(to: path)
        try snapshot(#""email":"a@example.invalid","quota":{}"#, at: 400).save(to: path)
        try snapshot(#""agent_state":"authenticating""#, at: 401).save(to: path)
        try snapshot(rows, at: 402).save(to: path)
        #expect(AntigravityQuota.load(from: path) == first)
        #expect(!first.isCurrent(first.rows[0], at: now.addingTimeInterval(402)))

        let switched = try snapshot(#""email":"b@example.invalid","quota":{}"#, at: 410)
        try switched.save(to: path)
        try snapshot(rows, at: 411).save(to: path)
        try snapshot(#""email":"a@example.invalid","# + rows, at: 409).save(to: path)
        #expect(AntigravityQuota.load(from: path) == switched)

        let second = try snapshot(#""email":"b@example.invalid","# + rows, at: 412)
        try second.save(to: path)
        #expect(AntigravityQuota.load(from: path) == second)
    }
}
