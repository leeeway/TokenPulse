import AppKit
import ApplicationServices
import Darwin
import Foundation

private let antigravityID = "com.google.antigravity"
private let otherWindowID = "io.github.leeeway.TokenPulse.TestFocus"
private let clock = ProcessInfo.processInfo

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private struct FileStamp {
    let size: off_t
    let inode: ino_t
    let mtime: timespec

    init(_ file: URL) throws {
        var info = stat()
        guard file.path.withCString({ stat($0, &info) }) == 0 else {
            throw TestFailure(description: "Could not read snapshot metadata")
        }
        size = info.st_size
        inode = info.st_ino
        mtime = info.st_mtimespec
    }

    func hasSameSizeAndTime(as other: FileStamp) -> Bool {
        size == other.size && mtime.tv_sec == other.mtime.tv_sec && mtime.tv_nsec == other.mtime.tv_nsec
    }
}

private struct Snapshot {
    let observed = Int64(Date().timeIntervalSince1970)
    let fiveHour: Int
    let weekly: Int
    let fiveHourReset: Int64
    let weeklyReset: Int64

    init(expired: Bool) {
        fiveHour = expired ? 37 : 92
        weekly = expired ? 82 : 72
        fiveHourReset = observed + (expired ? -180 : 15)
        weeklyReset = observed + (expired ? -120 : 604_800)
    }

    func write(to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1, "observedAt": observed, "account": "1a2b3c4d",
            "rows": [
                ["bucket": "gemini-5h", "remainingPercent": fiveHour, "resetAt": fiveHourReset],
                ["bucket": "gemini-weekly", "remainingPercent": weekly, "resetAt": weeklyReset]
            ]
        ], options: [.sortedKeys])
        let temporary = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: temporary) }
        try data.write(to: temporary)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_735_689_600)],
                                  ofItemAtPath: temporary.path)
        guard temporary.path.withCString({ source in file.path.withCString { rename(source, $0) } }) == 0 else {
            throw TestFailure(description: "Could not atomically publish the test snapshot")
        }
    }

    func matches(_ labels: [String], fiveHourPending: Bool, weeklyPending: Bool, weeklyHistorical: Bool) -> Bool {
        let weeklyReading = weeklyHistorical ? "上次同步剩余 \(weekly)%" : "剩余 \(weekly)%"
        return hasRow(labels, "gemini · 5 小时", fiveHourPending ? "待更新" : "剩余 \(fiveHour)%", fiveHourReset) &&
            hasRow(labels, "gemini · 周", weeklyPending ? "待更新" : weeklyReading, weeklyReset)
    }

    private func hasRow(_ labels: [String], _ name: String, _ balance: String, _ reset: Int64) -> Bool {
        guard let row = labels.firstIndex(of: name), row + 2 < labels.count,
              labels[row + 1] == balance else { return false }
        let date = Date(timeIntervalSince1970: Double(reset))
        // The package's development region is zh_CN. The test tool has no bundle locale.
        let fields = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = fields.year, let month = fields.month, let day = fields.day,
              let hour = fields.hour, let minute = fields.minute else { return false }
        let dayText = "\(year)年\(month)月\(day)日"
        let minuteText = String(format: "%02d", minute)
        let period = hour < 12 ? "上午" : "下午"
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        let formats = [
            date.formatted(date: .abbreviated, time: .shortened),
            "\(dayText) \(period)\(hour12):\(minuteText)",
            "\(dayText) \(hour):\(minuteText)",
            "\(dayText) \(String(format: "%02d", hour)):\(minuteText)"
        ]
        let actual = labels[row + 2].filter { !$0.isWhitespace }
        return formats.contains { ("重置 " + $0).filter { !$0.isWhitespace } == actual }
    }
}

private struct Window {
    let owner: pid_t
    let number: Int
    let frame: CGRect
}

private func floatingWindows() -> [Window] {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    return rows.compactMap { row in
        guard (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 3,
              let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let number = (row[kCGWindowNumber as String] as? NSNumber)?.intValue,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
        return Window(owner: owner, number: number, frame: frame)
    }
}

private func readText(from pid: pid_t) -> [String] {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.4)
    func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value as? T
    }
    func walk(_ element: AXUIElement, depth: Int) -> [String] {
        guard depth < 11 else { return [] }
        let values: [String] = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            .compactMap { attribute(element, $0) }
        let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
        return values + children.flatMap { walk($0, depth: depth + 1) }
    }
    let windows: [AXUIElement] = attribute(root, kAXWindowsAttribute) ?? []
    return windows.flatMap { walk($0, depth: 0) }
}

private func wait<T>(_ description: String, seconds: Double = 8, until ready: () -> T?) throws -> T {
    let deadline = clock.systemUptime + seconds
    repeat {
        if let result = ready() { return result }
        Thread.sleep(forTimeInterval: 0.05)
    } while clock.systemUptime < deadline
    throw TestFailure(description: "Timed out waiting for \(description)")
}

private func activate(_ bundle: String, application: String) throws {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    // The temporary fixture bundles need not be in the Launch Services registry.
    command.arguments = ["-a", application]
    try command.run()
    command.waitUntilExit()
    guard command.terminationStatus == 0 else { throw TestFailure(description: "Could not activate \(bundle)") }
    _ = try wait("\(bundle) in the foreground") {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle ? true : nil
    }
}

private func openDetails(_ pid: pid_t, compactReadings: [String] = []) throws -> Window {
    let capsule = try wait("collapsed TokenPulse capsule") {
        floatingWindows().first { $0.owner == pid && (20...40).contains($0.frame.height) }
    }
    if !compactReadings.isEmpty {
        _ = try wait("both quota labels on the collapsed capsule") {
            readText(from: pid).contains { label in compactReadings.allSatisfy { label.contains($0) } } ? true : nil
        }
    }
    let point = CGPoint(x: capsule.frame.midX, y: capsule.frame.midY)
    guard floatingWindows().first(where: { $0.frame.contains(point) })?.owner == pid else {
        throw TestFailure(description: "The test capsule is covered by another window")
    }
    let source = CGEventSource(stateID: .hidSystemState)
    for type: CGEventType in [.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }
    return try wait("expanded TokenPulse details") {
        floatingWindows().first { $0.owner == pid && $0.number == capsule.number && $0.frame.height > 80 }
    }
}

private func verifyDetails(_ expected: Snapshot, pid: pid_t, window: Window, description: String,
                           fiveHourPending: Bool = false, weeklyPending: Bool = false, weeklyHistorical: Bool = false) throws {
    var lastLabels: [String] = []
    do {
        _ = try wait(description, seconds: 4) {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == antigravityID,
                  floatingWindows().contains(where: { $0.owner == pid && $0.number == window.number && $0.frame.height > 80 })
            else { return nil as Bool? }
            lastLabels = readText(from: pid)
            return expected.matches(lastLabels, fiveHourPending: fiveHourPending, weeklyPending: weeklyPending,
                                    weeklyHistorical: weeklyHistorical) ? true : nil
        }
    } catch {
        throw TestFailure(description: "\(error). Visible labels: \(lastLabels.joined(separator: " / "))")
    }
    print(lastLabels.joined(separator: " / "))
}

private func run(_ file: URL, pid: pid_t, hostApplication: String, focusApplication: String) throws {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
        throw TestFailure(description: "The runner needs accessibility and mouse event access")
    }
    try activate(antigravityID, application: hostApplication)
    let hostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

    func requireHidden() throws {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == otherWindowID,
              floatingWindows().allSatisfy({ $0.owner != pid }), kill(pid, 0) == 0 else {
            throw TestFailure(description: "TokenPulse did not remain running with its capsule hidden")
        }
    }

    func hide() throws {
        try activate(otherWindowID, application: focusApplication)
        _ = try wait("capsule to hide") { floatingWindows().allSatisfy { $0.owner != pid } ? true : nil }
        try requireHidden()
    }

    func reopen(compactReadings: [String] = []) throws -> Window {
        try activate(antigravityID, application: hostApplication)
        guard kill(pid, 0) == 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == hostPID else {
            throw TestFailure(description: "A different process was reopened")
        }
        return try openDetails(pid, compactReadings: compactReadings)
    }

    let initial = try openDetails(pid)
    let expired = Snapshot(expired: true)
    try expired.write(to: file)
    try verifyDetails(expired, pid: pid, window: initial, description: "both pending quotas",
                      fiveHourPending: true, weeklyPending: true)

    try hide()
    let before = try FileStamp(file)
    let fresh = Snapshot(expired: false)
    try fresh.write(to: file)
    let after = try FileStamp(file)
    guard before.hasSameSizeAndTime(as: after), before.inode != after.inode else {
        throw TestFailure(description: "The replacement must preserve size and mtime and have a different inode")
    }
    Thread.sleep(forTimeInterval: 3.15)
    try requireHidden()

    let start = clock.systemUptime
    let reopened = try reopen()
    try verifyDetails(fresh, pid: pid, window: reopened, description: "both updated balances and reset times")
    print("Both quotas recovered in \(Int((clock.systemUptime - start) * 1000)) ms after returning and opening.")

    try hide()
    let reset = Date(timeIntervalSince1970: Double(fresh.fiveHourReset))
    guard Date() < reset else {
        throw TestFailure(description: "The 5-hour quota expired before the capsule was hidden")
    }
    let snapshot = try Data(contentsOf: file)
    Thread.sleep(forTimeInterval: reset.timeIntervalSinceNow + 0.1)
    try requireHidden()
    let unchanged = try FileStamp(file)
    guard unchanged.inode == after.inode, unchanged.hasSameSizeAndTime(as: after),
          try Data(contentsOf: file) == snapshot else {
        throw TestFailure(description: "The snapshot changed while waiting for the 5-hour reset")
    }
    let expiredWindow = try reopen(compactReadings: ["5h 待更新", "周 上次同步 \(fresh.weekly)%"])
    try verifyDetails(fresh, pid: pid, window: expiredWindow, description: "only the 5-hour quota pending",
                      fiveHourPending: true, weeklyHistorical: true)
    print("Only the 5-hour quota expired while hidden. The collapsed and expanded capsule labeled the previous weekly balance.")
}

@MainActor
private final class FixtureWindow: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = Bundle.main.bundleIdentifier == antigravityID ? "Offline Antigravity fixture" : "Focus fixture"
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

@main
private struct TestMain {
    @MainActor static func main() {
        if [antigravityID, otherWindowID].contains(Bundle.main.bundleIdentifier ?? "") {
            let app = NSApplication.shared
            let delegate = FixtureWindow()
            app.setActivationPolicy(.regular)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
            return
        }

        let args = CommandLine.arguments
        do {
            guard args.count >= 3 else { throw TestFailure(description: "Missing test snapshot path") }
            let file = URL(fileURLWithPath: args[2])
            switch args[1] {
            case "seed": try Snapshot(expired: true).write(to: file)
            case "run":
                guard args.count == 6, let pid = pid_t(args[3]), pid > 0 else {
                    throw TestFailure(description: "Expected the TokenPulse process ID and both fixture applications")
                }
                try run(file, pid: pid, hostApplication: args[4], focusApplication: args[5])
            default: throw TestFailure(description: "Unknown test mode")
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
