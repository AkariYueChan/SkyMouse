import AppKit
import ApplicationServices

// Quartz and AX both use global coordinates with the origin at the top left.
enum FullScreenEdge {
    static func point(in rect: CGRect) -> CGPoint {
        let inset = min(104, max(64, rect.height * 0.14))
        return CGPoint(x: rect.maxX.rounded(.down) - 1, y: (rect.maxY - inset).rounded())
    }

    // Some full-screen windows start below the camera housing. A maximized
    // window can also fit these bounds, so geometry alone never grants access.
    static func geometryFits(rect: CGRect, screen: CGRect) -> Bool {
        let top = rect.minY - screen.minY
        return !screen.isInfinite && !rect.isInfinite && rect.size.width >= 380 && rect.size.height >= 240 &&
            screen.size.width > 0 && screen.size.height > 0 &&
            screen.minX.isFinite && screen.maxX.isFinite && screen.maxY.isFinite &&
            rect.minX == screen.minX && rect.maxX == screen.maxX &&
            rect.maxY == screen.maxY && (0...64).contains(top)
    }

    // The arrow may straddle a neighboring display even with its tip inside
    // the game. Keep clear of the entire shared side, including offset screens.
    static func rightGuard(in screen: CGRect) -> CGRect {
        CGRect(x: screen.maxX + 1, y: screen.minY, width: 64, height: screen.height)
    }

    static func matches(_ values: [AnyObject], rect: CGRect) -> Bool {
        guard values.count == 3, CFGetTypeID(values[0]) == CFBooleanGetTypeID(),
              values[0] as? Bool == true, CFGetTypeID(values[1]) == AXValueGetTypeID(),
              CFGetTypeID(values[2]) == AXValueGetTypeID() else { return false }
        let position = values[1] as! AXValue
        let size = values[2] as! AXValue
        var origin = CGPoint.zero
        var extent = CGSize.zero
        return AXValueGetType(position) == .cgPoint && AXValueGetType(size) == .cgSize &&
            AXValueGetValue(position, .cgPoint, &origin) && AXValueGetValue(size, .cgSize, &extent) &&
            origin == rect.origin && extent == rect.size
    }

    // Call on entry or window replacement only. Missing AXFullScreen, stale
    // bounds or an unresponsive game all leave the normal window policy intact.
    static func confirmed(pid: pid_t, rect: CGRect) -> Bool {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var display = CGDirectDisplayID(), count: UInt32 = 0
        guard pid > 0, center.x.isFinite, center.y.isFinite,
              CGGetDisplaysWithPoint(center, 1, &display, &count) == .success,
              count == 1 else { return false }
        let screen = CGDisplayBounds(display)
        guard geometryFits(rect: rect, screen: screen),
              CGGetDisplaysWithRect(rightGuard(in: screen), 0, nil, &count) == .success,
              count == 0 else { return false }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.030
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(app, 0.014) == .success,
              AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let window = focused as! AXUIElement
        var owner: pid_t = 0
        var attributes: CFArray?
        let names = ["AXFullScreen", kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard ProcessInfo.processInfo.systemUptime < deadline,
              AXUIElementSetMessagingTimeout(window, 0.014) == .success,
              AXUIElementGetPid(window, &owner) == .success, owner == pid,
              AXUIElementCopyMultipleAttributeValues(window, names, [], &attributes) == .success,
              ProcessInfo.processInfo.systemUptime <= deadline,
              let values = attributes as? [AnyObject] else { return false }
        return matches(values, rect: rect)
    }
}
