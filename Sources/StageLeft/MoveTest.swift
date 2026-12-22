#if DEBUG
// Debug builds only: see "Diagnostics" in the README for why.

import AppKit

/// Moves the window a screen is staged around to each other screen and back,
/// once in a single step, as a menu command does, and once with the mouse
/// button held down, as a drag does. Checks that:
///
/// - the strip stays on the screen it left. It is sampled ten times a second,
///   so one that goes and comes back fails too;
/// - the window takes the stage where it was put, if that screen has one, and
///   is still there after working in another window on the first screen;
/// - it takes the stage again when it is moved back;
/// - a desktop reveal, which also empties the screen, still hides the strip.
///
/// Needs two copies of Tools/popup-helper.swift running, `partner` and `spare`.
enum MoveTest {
    private typealias Window = (app: NSRunningApplication, element: AXUIElement, id: CGWindowID)

    static func run(engine: StageEngine, preferences: Preferences) {
        Task { @MainActor in
            await pause(1.5)
            guard let home = Display.connected.first(where: { engine.leadWindow(on: $0) != nil }),
                  let area = home.axVisibleFrame,
                  let moved = window(titled: "PopTest Partner"),
                  let spare = window(titled: "PopTest Spare")
            else { finish("move test: needs a staged screen and both PopTest windows\n", passed: false) }

            let spot = CGPoint(x: area.minX + 500, y: area.minY + 200)
            _ = Accessibility.setPosition(spare.element, CGPoint(x: area.minX + 300, y: area.minY + 200))

            /// On stage on the first screen, with its strip showing.
            func stageAtHome() async -> Bool {
                _ = Accessibility.setPosition(moved.element, spot)
                moved.app.activate()
                _ = Accessibility.raise(moved.element)
                // Longer than usual if another app is slow to hide: macOS hides
                // and shows them in turn.
                for _ in 0..<30 {
                    await pause(0.5)
                    if screen(of: moved.id)?.id == home.id, engine.leadWindow(on: home) == moved.id,
                       stripShows(on: home) { return true }
                }
                return false
            }

            guard await stageAtHome() else {
                finish("move test: the PopTest window did not take the stage on \(home.name)\n", passed: false)
            }
            write("move test: from \(home.name), \(engine.tuckedWindows(on: home).count) in its strip\n")

            var passed = true
            for other in Display.connected where other.id != home.id {
                guard let there = other.axVisibleFrame else { continue }
                let target = CGPoint(x: there.midX - 200, y: there.midY - 150)
                for dragging in [false, true] {
                    guard await stageAtHome() else {
                        write("  the window would not come back to \(home.name): FAIL\n")
                        passed = false
                        continue
                    }
                    var gaps = 0
                    if dragging {
                        gaps = await carry(moved, to: target) { !stripShows(on: home) }
                    } else {
                        _ = Accessibility.setPosition(moved.element, target)
                    }
                    for _ in 0..<20 {
                        await pause(0.1)
                        if !stripShows(on: home) { gaps += 1 }
                    }

                    // On screen there, or on a desktop behind a full-screen app.
                    let left = screen(of: moved.id)?.id != home.id
                    let visible = screen(of: moved.id)?.id == other.id
                    let hasStage = preferences.state(for: other) && !engine.fullScreenDisplays.contains(other.id)
                    let leads = !visible || !hasStage || engine.leadWindow(on: other) == moved.id

                    // Back to work on the first screen, as clicking a tile does.
                    engine.bringBack(spare.id)
                    await pause(0.3)
                    engine.evaluate()
                    await pause(0.7)
                    let stayed = !engine.isTucked(moved.id)

                    // Moved back while it already has focus, so nothing but the
                    // move says so.
                    var retook = true
                    if visible {
                        moved.app.activate()
                        _ = Accessibility.raise(moved.element)
                        await pause(0.7)
                        _ = Accessibility.setPosition(moved.element, spot)
                        await pause(1)
                        retook = engine.leadWindow(on: home) == moved.id && engine.isTucked(spare.id)
                    }

                    let good = left && gaps == 0 && leads && stayed && retook
                    passed = passed && good
                    let faults = [left ? nil : "never left", gaps == 0 ? nil : "strip missing for \(gaps) samples",
                                  leads ? nil : "not on stage there", stayed ? nil : "tucked away there",
                                  retook ? nil : "not on stage once back"].compactMap { $0 }
                    write("  \(dragging ? "dragged" : "moved") to \(other.name)"
                        + "\(visible ? (hasStage ? ", staged" : ", not staged") : ", behind its full-screen app"): "
                        + "\(good ? "strip stayed throughout — PASS" : faults.joined(separator: ", ") + " — FAIL")\n")
                }
            }

            let staged = await stageAtHome()
            toggleDesktopReveal()
            await pause(1.5)
            let swept = screen(of: moved.id)?.id != home.id
            let hidden = !stripShows(on: home)
            toggleDesktopReveal()
            await pause(1.5)
            let returned = stripShows(on: home) && engine.leadWindow(on: home) == moved.id
            let good = staged && swept && hidden && returned
            passed = passed && good
            write("  desktop revealed: windows \(swept ? "swept aside" : "not swept aside"), strip \(hidden ? "gone" : "still showing"), "
                + "then \(returned ? "back" : "missing") — \(good ? "PASS" : "FAIL")\n")

            [moved.app, spare.app].forEach { $0.forceTerminate() }
            finish("", passed: passed)
        }
    }

    // MARK: - Moving the window

    /// Moves a window across with the mouse button held down, holds it there
    /// for longer than two strip refreshes, then lets go. macOS ignores
    /// synthetic events for dragging a window, but to Stage Left this is the
    /// same: a window changing screens while the button is down. Returns how
    /// many samples `gap` was true for on the way.
    @MainActor
    private static func carry(_ window: Window, to target: CGPoint, gap: () -> Bool) async -> Int {
        guard let frame = Accessibility.frame(window.element) else { return 0 }
        // Pressed on the window itself, so no other app sees the click.
        let pointer = CGEvent(source: nil)?.location ?? .zero
        let press = CGPoint(x: frame.midX, y: frame.midY)
        func post(_ type: CGEventType) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: press, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        post(.leftMouseDown)
        await pause(0.1)
        var gaps = 0
        for step in 1...22 {
            let part = min(CGFloat(step) / 10, 1)
            if step <= 10 {
                _ = Accessibility.setPosition(window.element, CGPoint(x: frame.minX + (target.x - frame.minX) * part,
                                                                      y: frame.minY + (target.y - frame.minY) * part))
            }
            await pause(0.1)
            if gap() { gaps += 1 }
        }
        post(.leftMouseUp)
        CGWarpMouseCursorPosition(pointer)
        return gaps
    }

    // MARK: - Looking at the result

    /// The screen a window can be seen on, or nil if it is on a desktop out of sight.
    private static func screen(of id: CGWindowID) -> Display? {
        WindowScanner.snapshot().display(of: id, among: Display.connected)
    }

    /// Whether a strip can be seen on this display. Its panel is the only
    /// window of ours at the floating level.
    private static func stripShows(on display: Display) -> Bool {
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return listed.contains { entry in
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == getpid(),
                  (entry[kCGWindowLayer as String] as? Int) == NSWindow.Level.floating.rawValue,
                  (entry[kCGWindowAlpha as String] as? Double ?? 0) > 0.5,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return Geometry.display(containing: frame, among: Display.connected)?.id == display.id
        }
    }

    // MARK: - Helpers

    private static func window(titled title: String) -> Window? {
        for app in NSWorkspace.shared.runningApplications where app.localizedName == "PopTest" {
            for (id, element) in Accessibility.allWindows(ofPID: app.processIdentifier)
            where Accessibility.title(element) == title { return (app, element, id) }
        }
        return nil
    }

    /// What the Show Desktop key does.
    private static func toggleDesktopReveal() {
        _ = CoreDockSendNotification("com.apple.showdesktop.awake" as CFString, 0)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func write(_ text: String) { FileHandle.standardError.write(Data(text.utf8)) }

    private static func finish(_ text: String, passed: Bool) -> Never {
        write(text)
        exit(passed ? 0 : 1)
    }
}

@_silgen_name("CoreDockSendNotification")
private func CoreDockSendNotification(_ name: CFString, _ unused: Int32) -> Int32
#endif
