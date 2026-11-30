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
                                                        size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        let expanded = AntigravityOverlayPlacement.frame(window: window, composer: composer, screen: screen,
                                                         size: CGSize(width: 276, height: 210), capsuleHeight: 26)
        // Compact pill sits inside the free gap of the bottom toolbar (clear of left model picker and right buttons).
        #expect(compact.minY == composer.minY + 11)
        #expect(compact.minX >= composer.minX + 240)
        #expect(compact.maxX <= composer.maxX - 190)
        // Expanded card floats cleanly above the composer, right-aligned, never covering input text or model picker.
        #expect(expanded.minY == composer.maxY + 8)
        #expect(expanded.maxX == composer.maxX)
        #expect(!expanded.intersects(composer))

        // Narrow composer (< 240 + width + 190): compact pill also floats cleanly above composer instead of overlapping model picker.
        let narrowComposer = CGRect(x: -900, y: 155, width: 420, height: 100)
        let aboveNarrow = AntigravityOverlayPlacement.frame(window: window, composer: narrowComposer, screen: screen,
                                                            size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        #expect(aboveNarrow.minY == narrowComposer.maxY + 8)
        #expect(aboveNarrow.maxX == narrowComposer.maxX)

        // Single-line text area returned by AX with wide enough width: sit in the toolbar row just below it.
        let singleLine = CGRect(x: -1020, y: 205, width: 864, height: 34)
        let belowText = AntigravityOverlayPlacement.frame(window: window, composer: singleLine, screen: screen,
                                                          size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        #expect(belowText.minY == singleLine.minY - 26 - 10)
        #expect(belowText.minX >= singleLine.minX + 240)

        let fallback = AntigravityOverlayPlacement.frame(window: window, composer: nil, screen: screen,
                                                         size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        #expect(fallback.minY == window.minY + 26)
        #expect(fallback.minX >= window.minX + 240)
        #expect(fallback.maxX <= window.maxX - 240)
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
