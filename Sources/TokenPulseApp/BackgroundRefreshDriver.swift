import AppKit
import Foundation

/// Display and reset timers run on the main queue. File observation runs off it.
final class BackgroundRefreshDriver: @unchecked Sendable {
    enum Trigger: Sendable {
        case logs, fallback, wake
        case quotaReset(Date)
    }
    private var fallbackTimer: Timer?
    private var codexProbeTimer: DispatchSourceTimer?
    private var displayTimer: Timer?
    private var resetTimer: Timer?
    private var scheduledReset: Date?
    private var monitor: LogChangeMonitor?
    private let center: NotificationCenter
    private var wakeObserver: NSObjectProtocol?
    private let refresh: @Sendable (Trigger) -> Void
    private let render: @Sendable () -> Void

    @MainActor
    init(directories: [URL], codexLogChangeProbe: (@Sendable () -> Bool)? = nil,
         refresh: @escaping @Sendable (Trigger) -> Void, render: @escaping @Sendable () -> Void) {
        self.refresh = refresh
        self.render = render
        center = NSWorkspace.shared.notificationCenter
        monitor = LogChangeMonitor(directories: directories) { refresh(.logs) }
        if let codexLogChangeProbe {
            // FSEvents can defer writes on a long-lived handle. Check a bounded
            // set of file stamps and reuse the event refresh throttle on changes.
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(250))
            let checkFiles: @Sendable () -> Void = {
                if codexLogChangeProbe() { refresh(.logs) }
            }
            timer.setEventHandler(handler: checkFiles)
            codexProbeTimer = timer
            timer.activate()
        }
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.monitor?.restartIfNeeded()
            refresh(.fallback)
        }
        fallbackTimer?.tolerance = 3
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.monitor?.restartIfNeeded()
            refresh(.wake)
        }
    }

    @MainActor
    func recoverWatchRoots() { monitor?.restartIfNeeded() }

    @MainActor
    func setVisible(_ visible: Bool) {
        displayTimer?.invalidate()
        displayTimer = nil
        if visible {
            displayTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [render] _ in render() }
            displayTimer?.tolerance = 1
        }
    }
    @MainActor
    func scheduleReset(at deadline: Date?) {
        guard deadline != scheduledReset else { return }
        scheduledReset = deadline
        resetTimer?.invalidate()
        resetTimer = nil
        guard let deadline else { return }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self, refresh] _ in
            Task { @MainActor [weak self] in
                guard let self, self.scheduledReset == deadline else { return }
                self.resetTimer = nil
                self.scheduledReset = nil
                refresh(.quotaReset(deadline))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resetTimer = timer
    }

    deinit {
        fallbackTimer?.invalidate()
        codexProbeTimer?.cancel()
        displayTimer?.invalidate()
        resetTimer?.invalidate()
        if let wakeObserver { center.removeObserver(wakeObserver) }
    }
}
