import Foundation
import TokenPulseCore

/// Watches the local status-line output while quota UI is visible.
@MainActor
final class AntigravityQuotaMonitor {
    private let location: URL
    private let clock: @Sendable () -> Date
    private let changed: (AppViewModel.AntigravityDisplay?) -> Void
    private var watcher: LogChangeMonitor?
    private var readTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var readPending = false
    private var snapshot: AntigravityQuota?
    private var publishedDisplay: AppViewModel.AntigravityDisplay?
    private var didPublish = false

    init(location: URL = AntigravityQuota.location, clock: @escaping @Sendable () -> Date,
         changed: @escaping (AppViewModel.AntigravityDisplay?) -> Void) {
        self.location = location
        self.clock = clock
        self.changed = changed
        // The status-line helper writes by atomic replacement, which can report
        // changes for the temporary file or its containing directory.
        watcher = LogChangeMonitor(directories: [location.deletingLastPathComponent()]) { [weak self] in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        guard let watcher else { return }
        if readTask != nil {
            readPending = true
            return
        }
        watcher.restartIfNeeded()
        let location = location
        readTask = Task { [weak self] in
            let value = await Task.detached(priority: .utility) { AntigravityQuota.load(from: location) }.value
            guard !Task.isCancelled, let self else { return }
            snapshot = value
            publish()
            readTask = nil
            if readPending {
                readPending = false
                refresh()
            }
        }
    }

    private func publish() {
        deadlineTask?.cancel()
        deadlineTask = nil
        let now = clock()
        let display = snapshot.map { AppViewModel.AntigravityDisplay(snapshot: $0, now: now) }
        if !didPublish || publishedDisplay != display {
            didPublish = true
            publishedDisplay = display
            changed(display)
        }
        guard let next = display?.nextTransition(after: now) else { return }
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now))) }
            catch { return }
            self?.publish()
        }
    }

    func stop() {
        watcher = nil
        readTask?.cancel()
        deadlineTask?.cancel()
    }
}
