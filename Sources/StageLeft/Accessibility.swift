import AppKit
import ApplicationServices

/// Thin, failure-tolerant wrappers over the Accessibility API.
///
/// Every call here can fail for ordinary reasons — the app quit mid-scan, the
/// window closed, the app refuses to be moved — so nothing throws. Callers
/// treat a nil as "skip this window".
enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Prompts once, showing the system's own explanation sheet.
    @discardableResult
    static func requestPermission() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func openSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    // MARK: - Attributes

    static func copyValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func windows(ofPID pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        return copyValue(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    static func title(_ window: AXUIElement) -> String? {
        copyValue(window, kAXTitleAttribute) as? String
    }

    static func subrole(_ window: AXUIElement) -> String? {
        copyValue(window, kAXSubroleAttribute) as? String
    }

    /// Whether the window is in macOS full screen, on its own Space.
    ///
    /// Asking the window directly beats measuring it: on a notched display a
    /// full-screen window does not cover the menu bar area, so it is not the
    /// same size as the screen and geometry comparisons miss it.
    static func isFullScreen(_ window: AXUIElement) -> Bool {
        (copyValue(window, "AXFullScreen") as? Bool) ?? false
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        (copyValue(window, kAXMinimizedAttribute) as? Bool) ?? false
    }

    /// Window frame in Accessibility coordinates: origin top-left of the
    /// primary display, y increasing downward.
    static func frame(_ window: AXUIElement) -> CGRect? {
        guard let posRef = copyValue(window, kAXPositionAttribute),
              let sizeRef = copyValue(window, kAXSizeAttribute)
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    @discardableResult
    static func setPosition(_ window: AXUIElement, _ point: CGPoint) -> Bool {
        var mutable = point
        guard let value = AXValueCreate(.cgPoint, &mutable) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    static func setSize(_ window: AXUIElement, _ size: CGSize) -> Bool {
        var mutable = size
        guard let value = AXValueCreate(.cgSize, &mutable) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
    }

    /// Moves and resizes a window. Position goes first and again last: an app
    /// can refuse a size that does not fit where the window is, and moving to
    /// a screen with a different scale can nudge it.
    static func setFrame(_ window: AXUIElement, _ frame: CGRect) {
        setPosition(window, frame.origin)
        setSize(window, frame.size)
        setPosition(window, frame.origin)
    }

    /// Takes a window into or out of macOS full screen. Animated, and it moves
    /// the window's screen onto or off its own Space.
    @discardableResult
    static func setFullScreen(_ window: AXUIElement, _ on: Bool) -> Bool {
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, on as CFBoolean) == .success
    }

    /// Every window of an app, including those on desktops not in front.
    ///
    /// The Windows attribute lists only windows on a desktop some screen is
    /// showing. The rest are reached by asking the app for its elements by
    /// number, as window switchers such as AltTab do: each answer is one quick
    /// round trip to the app, and the numbers of an app's windows are low.
    static func allWindows(ofPID pid: pid_t) -> [CGWindowID: AXUIElement] {
        var found: [CGWindowID: AXUIElement] = [:]
        var listed: CFTypeRef?
        // An app that does not answer the ordinary question would make each
        // of the thousand below wait too.
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString,
                                            &listed) == .success
        else { return found }
        // Not the toolbar strip a full-screen app keeps at the top of its
        // Space. Windows of a hidden app can read as dialogs, so the test is
        // for that strip's role rather than for ordinary windows.
        for element in listed as? [AXUIElement] ?? [] where subrole(element) != kAXUnknownSubrole as String {
            if let id = windowID(element) { found[id] = element }
        }
        let started = Date()
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(4..<8, with: withUnsafeBytes(of: Int32(0)) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f636f)) { Data($0) })
        for number in UInt64(0)..<1000 {
            // Normally a few hundredths of a second; never let one app hold things up.
            if number % 50 == 0, Date().timeIntervalSince(started) > 0.5 { break }
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: number) { Data($0) })
            guard let element = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue(),
                  subrole(element) == kAXStandardWindowSubrole as String,
                  let id = windowID(element), found[id] == nil
            else { continue }
            found[id] = element
        }
        return found
    }

    /// Brings a window to the front without activating anything else.
    @discardableResult
    static func raise(_ window: AXUIElement) -> Bool {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }

    /// A stable-enough identity for a window across scans.
    ///
    /// `_AXUIElementGetWindow` is the private call every window manager uses to
    /// get the real window number; without it we fall back to the element's own
    /// hash, which is stable while the window lives.
    static func windowID(_ window: AXUIElement) -> CGWindowID? {
        var id = CGWindowID(0)
        if _AXUIElementGetWindow(window, &id) == .success, id != 0 { return id }
        return nil
    }
}

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Makes an element from an app's process ID and the element's number. Private,
/// like `_AXUIElementGetWindow`; missing or refused, it returns nil.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ token: CFData) -> Unmanaged<AXUIElement>?
