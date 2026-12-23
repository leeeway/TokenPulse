import AppKit
import SwiftUI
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
                                                         size: CGSize(width: 276, height: 210), capsuleHeight: 26,
                                                         expanded: true)
        // Compact pill sits inside the free gap of the bottom toolbar (clear of left model picker and right buttons).
        #expect(compact.minY == composer.minY + 15)
        #expect(compact.minX >= composer.minX + 240)
        #expect(compact.maxX <= composer.maxX - 165)
        // Expanded card floats cleanly above the composer, right-aligned, never covering input text or model picker.
        #expect(expanded.minY == composer.maxY + 8)
        #expect(expanded.maxX == composer.maxX)
        #expect(!expanded.intersects(composer))
        // The first layout after a click must use the expanded anchor even
        // if the hosting view still reports the collapsed height.
        let firstExpanded = AntigravityOverlayPlacement.frame(window: window, composer: composer, screen: screen,
                                                             size: CGSize(width: 276, height: 26), capsuleHeight: 26,
                                                             expanded: true)
        #expect(firstExpanded.origin == expanded.origin)

        // Narrow composer (< 240 + width + 165): compact pill also floats cleanly above composer instead of overlapping model picker.
        let narrowComposer = CGRect(x: -900, y: 155, width: 420, height: 100)
        let aboveNarrow = AntigravityOverlayPlacement.frame(window: window, composer: narrowComposer, screen: screen,
                                                            size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        #expect(aboveNarrow.minY == narrowComposer.maxY + 8)
        #expect(aboveNarrow.maxX == narrowComposer.maxX)

        // Single-line text area returned by AX with wide enough width: sit in the toolbar row just below it.
        let singleLine = CGRect(x: -1020, y: 205, width: 864, height: 34)
        let belowText = AntigravityOverlayPlacement.frame(window: window, composer: singleLine, screen: screen,
                                                          size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        #expect(belowText.minY == singleLine.minY - 26 - 8)
        #expect(belowText.minX >= singleLine.minX + 240)

        let fallback = AntigravityOverlayPlacement.frame(window: window, composer: nil, screen: screen,
                                                         size: CGSize(width: 220, height: 26), capsuleHeight: 26)
        #expect(fallback.minY == window.minY + 30)
        #expect(fallback.minX >= window.minX + 240)
        #expect(fallback.maxX <= window.maxX - 240)
        #expect(window.contains(fallback))
        let expandedFallback = AntigravityOverlayPlacement.frame(window: window, composer: nil, screen: screen,
                                                                 size: CGSize(width: 276, height: 210), capsuleHeight: 26,
                                                                 expanded: true)
        #expect(expandedFallback.minY > fallback.maxY)
        #expect(window.contains(expandedFallback))
        #expect(AntigravityWindowLocator.appKitRect(CGRect(x: -100, y: -80, width: 500, height: 250), desktopTop: 900).minY == 730)
    }

    @Test @MainActor func formatsTokenSpeedCompactly() {
        #expect(AntigravityOverlayView.formatSpeed(0) == "0.0 tok/s")
        #expect(AntigravityOverlayView.formatSpeed(204.94) == "204.9 tok/s")
        #expect(AntigravityOverlayView.formatSpeed(1540) == "1.5k tok/s")
    }

    @Test @MainActor func expandedContentMeasuresBeforeThePanelMoves() {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: AntigravityOverlayView(
            state: AntigravityOverlayState(), toggleDetails: {}, disable: {}
        ))
        let frame = CGRect(x: 100, y: 100, width: 204, height: AntigravityOverlayView.capsuleHeight)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        let container = NSView(frame: CGRect(origin: .zero, size: frame.size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.contentView = container
        defer { panel.close() }

        #expect(hosting.fittingSize.height == frame.height)
        hosting.rootView.state.expanded = true
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height > frame.height)
        #expect(panel.frame == frame)

        hosting.rootView.state.expanded = false
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height == frame.height)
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
        let display = AppViewModel.AntigravityDisplay(snapshot: quota, now: now)
        #expect(display.minimumRemaining(for: .fiveHours) == .low(20))
        #expect(display.minimumRemaining(for: .weekly) == .ample(82))
        #expect(display.nextTransition(after: now) == quota.freshUntil)
        let stale = AppViewModel.AntigravityDisplay(snapshot: quota, now: quota.freshUntil)
        #expect(stale.minimumRemaining(for: .fiveHours) == .low(20))
        #expect(stale.isHistorical(for: .fiveHours))
        #expect(stale.minimumRemaining(for: .weekly) == .ample(82))
        let reset = try #require(quota.rows.first { $0.bucket == "gemini-5h" }).resetsAt
        let afterReset = AppViewModel.AntigravityDisplay(snapshot: quota, now: reset)
        #expect(afterReset.minimumRemaining(for: .fiveHours) == nil)
        #expect(afterReset.minimumRemaining(for: .weekly) == nil)
    }

    @Test @MainActor func watchesAtomicStatusLineWrites() async throws {
        try await verifyQuotaUpdates(throughFileEvents: true)
    }

    @Test(arguments: [true, false])
    @MainActor func expandedDetailsRecoverRepeatedlyFromLocalSnapshots(watchFileEvents: Bool) async throws {
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/TokenPulse-quota-recovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = folder.appendingPathComponent("antigravity-quota.json")
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let formatter = ISO8601DateFormatter()

        func snapshot(fiveHours: Double, weekly: Double, observedAt: Date,
                      fiveHourReset: Date, weeklyReset: Date) throws -> AntigravityQuota {
            let payload = Data("""
            {"product":"antigravity","email":"qa@example.invalid","quota":{
                "gemini-5h":{"remaining_fraction":\(fiveHours),"reset_time":"\(formatter.string(from: fiveHourReset))"},
                "gemini-weekly":{"remaining_fraction":\(weekly),"reset_time":"\(formatter.string(from: weeklyReset))"}
            }}
            """.utf8)
            return try #require(AntigravityQuota.parseStatusLine(payload, now: observedAt))
        }

        func save(_ quota: AntigravityQuota) throws {
            // The replay restores the old observation before each recovery.
            let payload = try JSONEncoder().encode(quota)
            if watchFileEvents {
                try payload.write(to: location, options: .atomic)
                return
            }
            // Publish a new file with the same size and mtime so the probe
            // cannot infer a replacement from either of those attributes.
            let manager = FileManager.default
            let replacement = folder.appendingPathComponent("replacement.json")
            try payload.write(to: replacement, options: .atomic)
            try manager.setAttributes([.modificationDate: now], ofItemAtPath: replacement.path)
            if manager.fileExists(atPath: location.path) {
                let previous = try manager.attributesOfItem(atPath: location.path)
                let next = try manager.attributesOfItem(atPath: replacement.path)
                try #require(previous[.size] as? NSNumber == next[.size] as? NSNumber)
                try #require(previous[.modificationDate] as? Date == next[.modificationDate] as? Date)
                _ = try manager.replaceItemAt(location, withItemAt: replacement, options: .usingNewMetadataOnly)
            } else {
                try manager.moveItem(at: replacement, to: location)
            }
        }

        let oldObservation = now.addingTimeInterval(-600)
        let expired = try snapshot(fiveHours: 0.37, weekly: 0.82, observedAt: oldObservation,
                                   fiveHourReset: now.addingTimeInterval(-120), weeklyReset: now.addingTimeInterval(-60))
        let lastWeeklyReset = now.addingTimeInterval(259_200)
        let partiallyExpired = try snapshot(fiveHours: 0.37, weekly: 0.82, observedAt: oldObservation,
                                            fiveHourReset: now.addingTimeInterval(-120), weeklyReset: lastWeeklyReset)
        let justExpired = try snapshot(fiveHours: 0.37, weekly: 0.82, observedAt: now.addingTimeInterval(-60),
                                       fiveHourReset: now.addingTimeInterval(-30), weeklyReset: lastWeeklyReset)
        try save(expired)
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: AntigravityOverlayView(
            state: AntigravityOverlayState(expanded: true), toggleDetails: {}, disable: {}
        ))
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: AntigravityOverlayView.expandedWidth, height: 230),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = hosting
        defer { panel.close() }
        let monitor = AntigravityQuotaMonitor(location: location, clock: { now },
                                             watchFileEvents: watchFileEvents,
                                             probeInterval: watchFileEvents ? nil : .milliseconds(120)) {
            hosting.rootView.state.display = $0
        }
        defer { monitor.stop() }

        func waitForDisplay(_ quota: AntigravityQuota) async throws -> AppViewModel.AntigravityDisplay {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            while hosting.rootView.state.display?.snapshot != quota, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            let display = try #require(hosting.rootView.state.display)
            try #require(display.snapshot == quota)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.rootView.state.expanded)
            #expect(hosting.fittingSize.height > AntigravityOverlayView.capsuleHeight)
            return display
        }

        // Keep the view and monitor alive across each expired-to-current transition.
        for (round, previous) in [expired, partiallyExpired, justExpired].enumerated() {
            let offset = Double(round) * 60
            let fiveHours = 81 + round
            let weekly = 61 + round
            if round > 0 { try save(previous) }
            let pending = try await waitForDisplay(previous)
            #expect(pending.minimumRemaining(for: .fiveHours) == nil)
            #expect(pending.reading(for: .fiveHours).compactText == "待更新")
            let fiveHourRow = try #require(previous.rows.first { $0.window == .fiveHours })
            #expect(pending.reading(for: fiveHourRow).detailText == "待更新")
            if round == 0 {
                #expect(pending.available.isEmpty)
                #expect(pending.reading(for: .weekly).compactText == "待更新")
            } else {
                #expect(pending.minimumRemaining(for: .weekly) == .ample(82))
                #expect(pending.isHistorical(for: .weekly))
                #expect(pending.available.map(\.resetsAt) == [lastWeeklyReset])
                #expect(pending.reading(for: .weekly).compactText == "上次同步 82%")
                let weeklyRow = try #require(previous.rows.first { $0.window == .weekly })
                #expect(pending.reading(for: weeklyRow).detailText == "上次同步剩余 82%")
            }

            let fresh = try snapshot(fiveHours: Double(fiveHours) / 100, weekly: Double(weekly) / 100,
                                     observedAt: now, fiveHourReset: now.addingTimeInterval(18_000 + offset),
                                     weeklyReset: now.addingTimeInterval(604_800 + offset))
            try save(fresh)
            let recovered = try await waitForDisplay(fresh)
            #expect(recovered.minimumRemaining(for: .fiveHours) == .ample(Double(fiveHours)))
            #expect(recovered.minimumRemaining(for: .weekly) == .ample(Double(weekly)))
            #expect(!recovered.isHistorical(for: .fiveHours))
            #expect(!recovered.isHistorical(for: .weekly))
            #expect(recovered.reading(for: .fiveHours).compactText == "\(fiveHours)%")
            let weeklyRow = try #require(fresh.rows.first { $0.window == .weekly })
            #expect(recovered.reading(for: weeklyRow).detailText == "剩余 \(weekly)%")
            #expect(recovered.available.map(\.resetsAt) == fresh.rows.map(\.resetsAt))
            #expect(recovered.available.map(\.resetsAt) != previous.rows.map(\.resetsAt))
        }
    }

    @Test @MainActor func repeatedQuotaReadsPublishOnlyChanges() async throws {
        try await verifyQuotaUpdates(throughFileEvents: false)
    }

    @MainActor private func verifyQuotaUpdates(throughFileEvents: Bool) async throws {
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/TokenPulse-quota-watch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let location = folder.appendingPathComponent("antigravity-quota.json")
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let fixture = Data("""
        {"product":"antigravity","quota":{"gemini-5h":{"remaining_fraction":0.4,"reset_time":"2026-12-10T10:00:00Z"}}}
        """.utf8)
        let quota = try #require(AntigravityQuota.parseStatusLine(fixture, now: now))
        var events: [AppViewModel.AntigravityDisplay?] = []
        let monitor = AntigravityQuotaMonitor(location: location, clock: { now }, probeInterval: nil) { events.append($0) }
        defer { monitor.stop() }
        for _ in 0..<40 where events.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        if !throughFileEvents {
            monitor.refresh()
            monitor.refresh()
        }
        try quota.save(to: location)
        if !throughFileEvents { monitor.refresh() }
        for _ in 0..<120 where events.last??.minimumRemaining(for: .fiveHours) == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(events.last??.minimumRemaining(for: .fiveHours) == .watch(40))

        let newPayload = Data(String(decoding: fixture, as: UTF8.self).replacingOccurrences(of: "0.4", with: "0.8").utf8)
        let updated = try #require(AntigravityQuota.parseStatusLine(newPayload, now: now))
        try updated.save(to: location)
        if !throughFileEvents { monitor.refresh() }
        for _ in 0..<120 where events.last??.minimumRemaining(for: .fiveHours) != .ample(80) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(events.last??.minimumRemaining(for: .fiveHours) == .ample(80))
        #expect(events.count == 3)
    }
}
