#if DEBUG
// Debug builds only: see "Diagnostics" in the README for why.

import AppKit

/// Checks that an app which takes four seconds to hide, as Notes can, goes into
/// the strip once and stays there: neither forgotten, which leaves it hidden
/// with nothing to bring it back, nor brought back and hidden again in a loop.
/// Needs two copies of Tools/popup-helper.swift running, `slow` and `partner`.
enum HideTest {
    static func run(engine: StageEngine) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            func window(titled title: String) -> (app: NSRunningApplication, element: AXUIElement, id: CGWindowID)? {
                for app in NSWorkspace.shared.runningApplications where app.localizedName == "PopTest" {
                    for (id, element) in Accessibility.allWindows(ofPID: app.processIdentifier)
                    where Accessibility.title(element) == title { return (app, element, id) }
                }
                return nil
            }
            guard let home = Display.connected.first(where: { engine.leadWindow(on: $0) != nil }),
                  let area = home.axVisibleFrame,
                  let slow = window(titled: "PopTest Slow"), let lead = window(titled: "PopTest Partner")
            else { write("hide test: needs a staged screen and both PopTest windows\n"); exit(1) }

            // On stage first, so that the hide being timed is the one below.
            _ = Accessibility.setPosition(slow.element, CGPoint(x: area.minX + 300, y: area.minY + 200))
            _ = Accessibility.setPosition(lead.element, CGPoint(x: area.minX + 800, y: area.minY + 200))
            slow.app.activate()
            _ = Accessibility.raise(slow.element)
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard engine.leadWindow(on: home) == slow.id else { write("hide test: the slow window did not take the stage\n"); exit(1) }

            // Notes gives up on questions while it hides, rather than holding
            // them until it has finished.
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
            lead.app.activate()
            _ = Accessibility.raise(lead.element)
            // Off the main thread, which a pass can hold up.
            let watcher = Task.detached { () -> (hidAfter: Double, returns: Int) in
                let started = Date()
                var wasShown = true, hidAfter = 0.0, returns = 0
                while Date().timeIntervalSince(started) < 13 {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    let shown = WindowScanner.snapshot().onScreenIDs.contains(slow.id)
                    if wasShown, !shown, hidAfter == 0 { hidAfter = Date().timeIntervalSince(started) }
                    if !wasShown, shown { returns += 1 }
                    wasShown = shown
                }
                return (hidAfter, returns)
            }
            var forgotten = 0, tucked = false
            let started = Date()
            while Date().timeIntervalSince(started) < 12 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                // Passes keep coming while the app makes up its mind.
                engine.evaluate()
                if engine.isTucked(slow.id) { tucked = true } else if tucked { forgotten += 1 }
            }
            let (hidAfter, returns) = await watcher.value
            let passed = tucked && hidAfter > 0 && returns == 0 && forgotten == 0 && slow.app.isHidden
            write("hide test: hidden after \(String(format: "%.1f", hidAfter)) s; came back \(returns) times, "
                + "missing from the strip in \(forgotten) passes — \(passed ? "PASS" : "FAIL")\n")
            [slow.app, lead.app].forEach { $0.forceTerminate() }
            exit(passed ? 0 : 1)
        }
    }

    private static func write(_ text: String) { FileHandle.standardError.write(Data(text.utf8)) }
}
#endif
