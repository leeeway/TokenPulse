import Darwin
import Foundation
import TokenPulseCore

/// Watches the local status-line output while quota UI is visible.
@MainActor
final class AntigravityQuotaMonitor {
    private struct FileStamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init?(_ location: URL) {
            var info = stat()
            let regularFile = location.withUnsafeFileSystemRepresentation { path in
                guard let path, stat(path, &info) == 0 else { return false }
                return info.st_mode & S_IFMT == S_IFREG
            }
            guard regularFile else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    private let location: URL
    private let clock: @Sendable () -> Date
    private let changed: (AppViewModel.AntigravityDisplay?) -> Void
    private var watcher: LogChangeMonitor?
    private var probeTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var nextTransition: Date?
    private var stopped = false
    private var readPending = false
    private var lastReadStamp: FileStamp?
    private var snapshot: AntigravityQuota?
    private var publishedDisplay: AppViewModel.AntigravityDisplay?
    private var didPublish = false

    init(location: URL = AntigravityQuota.location, clock: @escaping @Sendable () -> Date,
         watchFileEvents: Bool = true, probeInterval: Duration? = .seconds(2),
         changed: @escaping (AppViewModel.AntigravityDisplay?) -> Void) {
        self.location = location
        self.clock = clock
        self.changed = changed
        // The status-line helper writes by atomic replacement, which can report
        // changes for the temporary file or its containing directory.
        if watchFileEvents {
            watcher = LogChangeMonitor(directories: [location.deletingLastPathComponent()]) { [weak self] in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        refresh()
        // Some directories do not reliably deliver FSEvents. Check one file's
        // metadata off the main actor while this monitor is active.
        if let probeInterval {
            probeTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: probeInterval, tolerance: .milliseconds(250)) }
                    catch { break }
                    guard let self else { break }
                    readSnapshot(force: false)
                }
            }
        }
    }

    func refresh() {
        readSnapshot(force: true)
    }

    private func readSnapshot(force: Bool) {
        guard !stopped else { return }
        // Wall time can cross a reset before the relative sleep completes.
        // Reuse the visible UI's existing probe even when the file is unchanged.
        if let nextTransition, clock() >= nextTransition { publish() }
        if readTask != nil {
            readPending = readPending || force
            return
        }
        if force { watcher?.restartIfNeeded() }
        let location = location
        let previousStamp = lastReadStamp
        readTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> (FileStamp?, AntigravityQuota?)? in
                // Take the stamp before reading so a replacement during the
                // read remains detectable on the next probe.
                let stamp = FileStamp(location)
                guard force || stamp != previousStamp else { return nil }
                let quota = stamp == nil ? nil : AntigravityQuota.load(from: location)
                return (stamp, quota)
            }.value
            guard !Task.isCancelled, let self else { return }
            if let (stamp, quota) = result {
                lastReadStamp = stamp
                snapshot = quota
                publish()
            }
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
        nextTransition = display?.nextTransition(after: now)
        guard let next = nextTransition else { return }
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now))) }
            catch { return }
            self?.publish()
        }
    }

    func stop() {
        stopped = true
        watcher = nil
        probeTask?.cancel()
        readTask?.cancel()
        deadlineTask?.cancel()
    }
}
