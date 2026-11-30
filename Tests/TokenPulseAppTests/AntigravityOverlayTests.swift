import Foundation
import Testing
import TokenPulseCore
@testable import TokenPulseApp

struct AntigravityOverlayTests {
    @Test func positionsInsideComposerToolbarAndClampsToSecondaryDisplay() {
        let screen = CGRect(x: -1280, y: 80, width: 1280, height: 880)
        let window = CGRect(x: -1200, y: 130, width: 1160, height: 780)
        let composer = CGRect(x: -1020, y: 155, width: 864, height: 112)
        let compact = AntigravityOverlayPlacement.frame(window: window, composer: composer, screen: screen,
                                                        size: CGSize(width: 240, height: 26), capsuleHeight: 26)
        let expanded = AntigravityOverlayPlacement.frame(window: window, composer: composer, screen: screen,
                                                         size: CGSize(width: 276, height: 210), capsuleHeight: 26)
        #expect(compact.minY == composer.minY + 10)
        #expect(compact.midX == composer.midX)
        #expect(expanded.minY == compact.minY)
        #expect(expanded.midX == composer.midX)

        // Single-line text area returned by AX: sit in the toolbar row just below it.
        let singleLine = CGRect(x: -1020, y: 205, width: 864, height: 34)
        let belowText = AntigravityOverlayPlacement.frame(window: window, composer: singleLine, screen: screen,
                                                          size: CGSize(width: 240, height: 26), capsuleHeight: 26)
        #expect(belowText.minY == singleLine.minY - 26 - 10)
        #expect(belowText.midX == singleLine.midX)

        let fallback = AntigravityOverlayPlacement.frame(window: window, composer: nil, screen: screen,
                                                         size: CGSize(width: 240, height: 26), capsuleHeight: 26)
        #expect(fallback.minY == window.minY + 34)
        #expect(fallback.midX == window.midX)
        #expect(window.contains(fallback))
        #expect(AntigravityWindowLocator.appKitRect(CGRect(x: -100, y: -80, width: 500, height: 250), desktopTop: 900).minY == 730)
    }

    @Test @MainActor func formatsTokenSpeedCompactly() {
        #expect(AntigravityOverlayView.formatSpeed(0) == "0.0 tok/s")
        #expect(AntigravityOverlayView.formatSpeed(204.94) == "204.9 tok/s")
        #expect(AntigravityOverlayView.formatSpeed(1540) == "1.5k tok/s")
    }

    @Test @MainActor func summarizesEachWindowWhileExcludingExpiredRows() throws {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let fixture = Data("""
        {"product":"antigravity","quota":{
           "gemini-5h":{"remaining_fraction":0.4,"reset_time":"2026-12-10T10:00:00Z"},
           "claude-five-hour":{"remaining_fraction":0.2,"reset_time":"2026-12-10T10:00:00Z"},
           "gemini-weekly":{"remaining_fraction":0.82,"reset_time":"2026-12-10T10:00:00Z"},
           "claude-weekly":{"remaining_fraction":0.0,"reset_time":"2026-11-01T10:00:00Z"},
           "unclassified":{"remaining_fraction":0.0,"reset_time":"2026-12-10T10:00:00Z"}
        }}
        """.utf8)
        let quota = try #require(AntigravityQuota.parseStatusLine(fixture, now: now))
        let display = AppViewModel.AntigravityDisplay(snapshot: quota, current: quota.rows.filter { quota.isCurrent($0, at: now) })
        #expect(display.minimumRemaining(for: .fiveHours) == .low(20))
        #expect(display.minimumRemaining(for: .weekly) == .ample(82))
        let stale = AppViewModel.AntigravityDisplay(snapshot: quota, current: [])
        #expect(stale.minimumRemaining(for: .fiveHours) == nil)
        #expect(stale.minimumRemaining(for: .weekly) == nil)
    }
}
