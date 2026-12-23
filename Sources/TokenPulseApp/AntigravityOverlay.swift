import AppKit
import ApplicationServices
import SwiftUI
import TokenPulseCore

@MainActor
final class AntigravityOverlayController {
    private static let bundleIdentifier = "com.google.antigravity"
    private var state = AntigravityOverlayState()
    private let visibilityChanged: (Bool) -> Void
    private let disable: () -> Void
    private var activationObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var tracker: Task<Void, Never>?
    private var targetPID: pid_t?
    private var targetWindow: CGRect?
    private var composer: CGRect?
    private var lastComposerProbe: TimeInterval = -.infinity
    private var panel: NSPanel?
    private var hosting: NSHostingView<AntigravityOverlayView>?
    private var isVisible = false

    init(visibilityChanged: @escaping (Bool) -> Void, disable: @escaping () -> Void) {
        self.visibilityChanged = visibilityChanged
        self.disable = disable
    }

    func setEnabled(_ enabled: Bool) {
        let center = NSWorkspace.shared.notificationCenter
        if enabled, activationObserver == nil {
            activationObserver = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.reconcileForeground() }
            }
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.layout() }
            }
            reconcileForeground()
        } else if !enabled, let observer = activationObserver {
            center.removeObserver(observer)
            activationObserver = nil
            if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
            screenObserver = nil
            stopTracking()
        }
    }

    static func requestPrecisePlacementPermission() {
        // The C constant imports as mutable global state in Swift 6.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func updateDisplay(_ display: AppViewModel.AntigravityDisplay?) {
        guard state.display != display else { return }
        state.display = display
        scheduleLayout()
    }

    func updateTokensPerSecond(_ rate: Double) {
        let clamped = rate.isFinite ? max(0, rate) : 0
        let previous = state.tokensPerSecond
        guard (previous > 0) != (clamped > 0)
            || AntigravityOverlayView.formatSpeed(previous) != AntigravityOverlayView.formatSpeed(clamped) else { return }
        state.tokensPerSecond = clamped
        scheduleLayout()
    }

    private func reconcileForeground() {
        guard activationObserver != nil,
              let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == Self.bundleIdentifier else {
            stopTracking()
            return
        }
        let pid = app.processIdentifier
        guard targetPID != pid else { return }
        stopTracking()
        targetPID = pid
        // Track only Antigravity's foreground window. Geometry reads and the
        // occasional accessibility probe stay off the main actor.
        tracker = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.track(pid: pid)
                do { try await Task.sleep(for: .milliseconds(420), tolerance: .milliseconds(70)) }
                catch { break }
            }
        }
    }

    private func track(pid: pid_t) async {
        let previousWindow = targetWindow
        let probeDue = ProcessInfo.processInfo.systemUptime - lastComposerProbe >= 2
        let result = await Task.detached(priority: .utility) { () -> (CGRect?, CGRect?, Bool) in
            let window = AntigravityWindowLocator.frontWindow(for: pid)
            let probe = window != nil && (probeDue || window != previousWindow)
            let composer = probe ? window.flatMap { AntigravityWindowLocator.composer(for: pid, in: $0) } : nil
            return (window, composer, probe)
        }.value
        guard !Task.isCancelled, targetPID == pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        guard let window = result.0 else {
            targetWindow = nil
            composer = nil
            hide()
            return
        }
        let windowMoved = targetWindow != window
        let previousComposer = composer
        targetWindow = window
        if result.2 {
            composer = result.1
            lastComposerProbe = ProcessInfo.processInfo.systemUptime
        }
        if windowMoved || previousComposer != composer || !isVisible || panel?.isVisible == false {
            layout()
        }
    }

    private func stopTracking() {
        tracker?.cancel()
        tracker = nil
        targetPID = nil
        targetWindow = nil
        composer = nil
        lastComposerProbe = -.infinity
        hide()
    }

    private func hide() {
        guard isVisible else { return }
        panel?.orderOut(nil)
        state.expanded = false
        isVisible = false
        visibilityChanged(false)
    }

    private func makePanelIfNeeded() {
        guard panel == nil else { return }
        let content = AntigravityOverlayView(state: state, toggleDetails: { [weak self] in
            guard let self else { return }
            state.expanded.toggle()
            scheduleLayout()
        }, disable: disable)
        let hosting = AntigravityOverlayHostingView(rootView: content)
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        // Keep SwiftUI's intrinsic size from resizing the window around its
        // old top edge. The controller sets the size and origin together.
        let container = NSView()
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.title = "TokenPulse Antigravity 输入框状态条"
        panel.contentView = container
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        self.hosting = hosting
        self.panel = panel
    }

    private func scheduleLayout() {
        guard isVisible else { return }
        Task { @MainActor [weak self] in self?.layout() }
    }

    private func layout() {
        guard let targetWindow, let primary = NSScreen.screens.first else { return }
        let window = AntigravityWindowLocator.appKitRect(targetWindow, desktopTop: primary.frame.maxY)
        let composer = composer.map { AntigravityWindowLocator.appKitRect($0, desktopTop: primary.frame.maxY) }
        let anchor = composer ?? window
        guard let screen = NSScreen.screens.filter({ $0.frame.intersects(anchor) }).max(by: {
            intersectionArea($0.frame, anchor) < intersectionArea($1.frame, anchor)
        }) else {
            hide()
            return
        }
        makePanelIfNeeded()
        guard let panel, let hosting else { return }
        if hosting.rootView.state != state { hosting.rootView.state = state }
        if panel.hasShadow != state.expanded { panel.hasShadow = state.expanded }
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let width = state.expanded ? AntigravityOverlayView.expandedWidth : min(max(ceil(fitting.width), 204), 276)
        let height = state.expanded ? max(AntigravityOverlayView.capsuleHeight, ceil(fitting.height)) : AntigravityOverlayView.capsuleHeight
        let frame = AntigravityOverlayPlacement.frame(window: window, composer: composer, screen: screen.visibleFrame,
                                                       size: CGSize(width: width, height: height),
                                                       capsuleHeight: AntigravityOverlayView.capsuleHeight,
                                                       expanded: state.expanded)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !isVisible {
            isVisible = true
            visibilityChanged(true)
        }
    }

    private func intersectionArea(_ first: CGRect, _ second: CGRect) -> CGFloat {
        let intersection = first.intersection(second)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}

private final class AntigravityOverlayHostingView: NSHostingView<AntigravityOverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct AntigravityOverlayState: Equatable {
    var display: AppViewModel.AntigravityDisplay?
    var tokensPerSecond: Double = 0
    var expanded = false
}

struct AntigravityOverlayView: View {
    static let expandedWidth: CGFloat = 276
    static let capsuleHeight: CGFloat = 26
    private static let lavenderAccent = Color(red: 0.48, green: 0.43, blue: 0.96)
    private static let speedBlue = Color(red: 0.14, green: 0.45, blue: 0.72)

    var state: AntigravityOverlayState
    let toggleDetails: () -> Void
    let disable: () -> Void

    static func formatSpeed(_ tokensPerSecond: Double) -> String {
        guard tokensPerSecond.isFinite, tokensPerSecond > 0 else { return "0.0 tok/s" }
        if tokensPerSecond >= 1000 {
            return String(format: "%.1fk tok/s", tokensPerSecond / 1000)
        }
        return String(format: "%.1f tok/s", tokensPerSecond)
    }

    private var cornerRadius: CGFloat { state.expanded ? 12 : Self.capsuleHeight / 2 }

    var body: some View {
        VStack(spacing: 0) {
            if state.expanded {
                expandedSection
                Divider()
            }
            compactPillButton
        }
        .frame(width: state.expanded ? Self.expandedWidth : nil)
        .frame(maxWidth: Self.expandedWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(pillBackground)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(pillBorder)
    }

    private var expandedSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Antigravity 配额").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("收起", action: toggleDetails)
                    .buttonStyle(.borderless)
            }
            if let display = state.display {
                if display.snapshot.rows.count > 4 {
                    ScrollView { AntigravityQuotaDetails(display: display) }
                        .frame(height: 172)
                } else {
                    AntigravityQuotaDetails(display: display)
                }
            } else {
                Text("尚未收到 agy CLI 配额快照。请先完成官方 agy CLI 安装与登录，运行一次后自动同步 5h / 周余额与重置时间。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("关闭输入框展示", action: disable)
                .buttonStyle(.borderless)
        }
        .controlSize(.small)
        .font(.system(size: 11))
        .padding(11)
    }

    private var accessibilitySummary: String {
        let windows = [AntigravityQuota.Window.fiveHours, .weekly].map {
            let reading = state.display?.reading(for: $0) ?? .pending
            return "\($0.shortLabel) \(reading.compactText)"
        }.joined(separator: "，")
        return windows + "，Antigravity 近 5 分钟均速 " + Self.formatSpeed(state.tokensPerSecond)
    }

    private var compactPillButton: some View {
        Button(action: toggleDetails) {
            let fiveHours = state.display?.reading(for: .fiveHours) ?? .pending
            let weekly = state.display?.reading(for: .weekly) ?? .pending
            let bothHistorical = fiveHours.isHistorical && weekly.isHistorical
            HStack(spacing: 7) {
                statusDot
                if bothHistorical {
                    Text("上次同步").foregroundStyle(.secondary).fixedSize()
                }
                balance(.fiveHours, reading: fiveHours, sharedLabel: bothHistorical)
                balance(.weekly, reading: weekly, sharedLabel: bothHistorical)
                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 1, height: 12)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        speedRing
                        speedText()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    speedText().fixedSize(horizontal: true, vertical: false)
                    speedText(showsWindow: false).minimumScaleFactor(0.65)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: Self.capsuleHeight)
            .frame(maxWidth: state.expanded ? .infinity : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.expanded ? "收起 TokenPulse 配额明细" : "打开 TokenPulse 配额明细")
        .accessibilityValue(accessibilitySummary)
        .help("速率为 Antigravity 近 5 分钟均值。点击查看各周期余额与重置时间。")
    }

    private func speedText(showsWindow: Bool = true) -> some View {
        Text((showsWindow ? "5m " : "") + Self.formatSpeed(state.tokensPerSecond))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Self.speedBlue)
            .monospacedDigit()
            .lineLimit(1)
    }

    private var pillBackground: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(Color(NSColor.controlBackgroundColor).opacity(state.expanded ? 0.55 : 0.72)))
    }

    private var pillBorder: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.75)
            .allowsHitTesting(false)
    }

    private var statusDotColor: Color {
        let fiveHour = liveIndicator(for: .fiveHours)
        let weekly = liveIndicator(for: .weekly)
        if case .low = fiveHour { return .red }
        if case .exhausted = fiveHour { return .red }
        if case .low = weekly { return .red }
        if case .exhausted = weekly { return .red }
        return Self.lavenderAccent
    }

    private func liveIndicator(for window: AntigravityQuota.Window) -> QuotaIndicator? {
        guard let display = state.display, !display.isHistorical(for: window) else { return nil }
        return display.minimumRemaining(for: window)
    }

    private var statusDot: some View {
        ZStack {
            Circle()
                .fill(statusDotColor.opacity(0.22))
                .frame(width: 10, height: 10)
            Circle()
                .fill(statusDotColor)
                .frame(width: 5, height: 5)
        }
        .accessibilityHidden(true)
    }

    private var ringProgress: CGFloat {
        if let pct = liveIndicator(for: .fiveHours)?.remainingPercent {
            return CGFloat(min(max(pct / 100.0, 0.08), 1.0))
        }
        return state.tokensPerSecond > 0 ? 0.35 : 0.22
    }

    private var speedRing: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.16), lineWidth: 1.6)
            Circle()
                .trim(from: 0, to: ringProgress)
                .stroke(Self.speedBlue, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }

    private func balanceColor(for indicator: QuotaIndicator) -> Color {
        switch indicator {
        case .ample: return Color(red: 0.16, green: 0.58, blue: 0.28)
        case .watch: return .primary
        case .low, .exhausted: return .red
        case .awaitingUpdate, .unknown: return .secondary
        }
    }

    private func balance(_ window: AntigravityQuota.Window, reading: AppViewModel.AntigravityDisplay.Reading,
                         sharedLabel: Bool) -> some View {
        let text = sharedLabel ? reading.indicator.percentText ?? reading.indicator.status : reading.compactText
        return HStack(spacing: 3) {
            Text(window.shortLabel)
                .foregroundStyle(.secondary)
            Text(text)
                .fontWeight(.semibold)
                .foregroundStyle(reading.isHistorical ? Color.secondary : balanceColor(for: reading.indicator))
                .monospacedDigit()
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}
