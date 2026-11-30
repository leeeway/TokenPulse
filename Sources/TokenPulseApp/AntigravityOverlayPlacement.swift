import ApplicationServices
import Foundation

struct AntigravityOverlayPlacement {
    /// Reserved horizontal width inside the composer's bottom toolbar:
    /// left side (`+ Model v`) and right side (`Auto v`, mic, send).
    private static let toolbarLeftReserved: CGFloat = 240
    private static let toolbarRightReserved: CGFloat = 190

    static func frame(window: CGRect, composer: CGRect?, screen: CGRect, size: CGSize, capsuleHeight: CGFloat) -> CGRect {
        let gap: CGFloat = 8
        let isExpanded = size.height > capsuleHeight + 1
        let x: CGFloat
        let base: CGFloat

        if let composer {
            let leftSafe = composer.minX + toolbarLeftReserved
            let rightSafe = composer.maxX - toolbarRightReserved
            let availableToolbarWidth = rightSafe - leftSafe

            if !isExpanded, availableToolbarWidth >= size.width {
                // Center the compact pill inside the free gap of the composer's bottom toolbar.
                x = leftSafe + (availableToolbarWidth - size.width) / 2
                if composer.height >= 64 {
                    base = composer.minY + 11
                } else {
                    base = max(window.minY + 12, composer.minY - capsuleHeight - 10)
                }
            } else {
                // Expanded card or narrow composer: float cleanly above the composer, right-aligned,
                // so we never cover the model selector (`+ Gemini ...`) or the typed prompt.
                x = composer.maxX - size.width
                base = composer.maxY + gap
            }
        } else {
            // Fallback without Accessibility permission: center in the chat column's free toolbar gap
            // (shifted slightly right of window.midX to account for the left sidebar, while keeping
            // >= 240pt clearance from the right edge so Auto/mic/send buttons are never covered).
            let preferredX = window.midX + 95 - size.width / 2
            let maxSafeX = window.maxX - 240 - size.width
            x = max(window.minX + toolbarLeftReserved, min(preferredX, maxSafeX))
            base = isExpanded ? (window.minY + 108) : (window.minY + 26)
        }

        let clampedX = min(max(x, screen.minX + gap), max(screen.minX + gap, screen.maxX - gap - size.width))
        let clampedY = min(max(base, screen.minY + gap), max(screen.minY + gap, screen.maxY - gap - size.height))
        let fallbackY = min(clampedY, max(screen.minY + gap, window.maxY - capsuleHeight - gap))
        return CGRect(origin: CGPoint(x: clampedX, y: composer == nil ? fallbackY : clampedY), size: size)
    }
}

enum AntigravityWindowLocator {
    // Window Server coordinates start at the top of the main display.
    static func appKitRect(_ rect: CGRect, desktopTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: desktopTop - rect.maxY, width: rect.width, height: rect.height)
    }

    static func frontWindow(for pid: pid_t) -> CGRect? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        return info.lazy.compactMap { entry -> CGRect? in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 380, rect.height >= 240 else { return nil }
            return rect
        }.first
    }

    /// Look at geometry and element metadata only. Never read AXValue (the typed text).
    static func composer(for pid: pid_t, in window: CGRect) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.06)
        if let element = related(app, kAXFocusedUIElementAttribute as String),
           let rect = candidate(element, within: window) { return rect }
        guard let windowElement = related(app, kAXFocusedWindowAttribute as String) else { return nil }
        var stack = [windowElement]
        let deadline = ProcessInfo.processInfo.systemUptime + 0.12
        var remaining = 80
        while let element = stack.popLast(), remaining > 0, ProcessInfo.processInfo.systemUptime < deadline {
            remaining -= 1
            if let rect = candidate(element, within: window) { return rect }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 24, &children) == .success,
               let children = children as? [AXUIElement] {
                // The composer usually follows the conversation content in the tree.
                stack.append(contentsOf: children)
            }
        }
        return nil
    }

    private static func candidate(_ element: AXUIElement, within window: CGRect) -> CGRect? {
        let role = attribute(element, kAXRoleAttribute as String) as? String
        guard role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox",
              let point = decoded(element, kAXPositionAttribute as String, .cgPoint, CGPoint.zero),
              let size = decoded(element, kAXSizeAttribute as String, .cgSize, CGSize.zero) else { return nil }
        let rect = CGRect(origin: point, size: size)
        guard window.insetBy(dx: -6, dy: -6).contains(rect),
              rect.width >= min(200, window.width * 0.4),
              (16...240).contains(rect.height),
              rect.midY >= window.minY + window.height * 0.57 else { return nil }
        let hints = ["AXIdentifier", "AXPlaceholderValue", kAXDescriptionAttribute as String]
            .compactMap { attribute(element, $0) as? String }
            .joined(separator: " ").lowercased()
        let identified = ["message input", "composer", "prompt", "ask anything", "消息输入", "提问"].contains(where: hints.contains)
        guard identified || (rect.width >= window.width * 0.48 && rect.maxY >= window.maxY - 170) else { return nil }
        return rect
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    private static func related(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = attribute(element, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(result, to: AXUIElement.self)
    }

    private static func decoded<T>(_ element: AXUIElement, _ name: String, _ type: AXValueType, _ empty: T) -> T? {
        guard let result = attribute(element, name), CFGetTypeID(result) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(result, to: AXValue.self)
        var output = empty
        let copied = withUnsafeMutablePointer(to: &output) { pointer in
            AXValueGetValue(value, type, pointer)
        }
        return copied ? output : nil
    }
}
