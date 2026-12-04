#if DEBUG
// Debug builds only: see "Diagnostics" in the README for why.

import AppKit

/// Checks that a popup from an app with no window on stage, or from a
/// background app such as the system's Touch ID box, leaves the stage alone.
/// Needs one copy of Tools/popup-helper.swift running in `prompt` or `agent`
/// mode, and a staged screen.
enum PromptTest {
    static func run(engine: StageEngine) {
        func write(_ text: String) { FileHandle.standardError.write(Data(text.utf8)) }
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }

        after(1.5) {
            guard let display = Display.connected.first(where: { engine.leadWindow(on: $0) != nil }),
                  let lead = engine.leadWindow(on: display)
            else { write("prompt test: no staged screen\n"); exit(1) }
            let before = Set(engine.tuckedWindows(on: display).map(\.id))
            write("  before: lead \(lead), \(before.count) tucked\n")

            var waited = 0.0
            func poll() {
                guard let helper = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "PopTest" }),
                      !Accessibility.windows(ofPID: helper.processIdentifier).isEmpty
                else {
                    waited += 0.25
                    if waited > 15 { write("prompt test: the popup never appeared\n"); exit(1) }
                    after(0.25, poll)
                    return
                }
                // The popup comes forward, as a real one does when it asks for something.
                helper.activate()
                after(1.5) {
                    let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing"
                    engine.evaluate()
                    let newlyTucked = Set(engine.tuckedWindows(on: display).map(\.id)).subtracting(before).count
                    let leadNow = engine.leadWindow(on: display)
                    let passed = front == "PopTest" && leadNow == lead && newlyTucked == 0
                    write("  popup in front (\(front)): lead \(leadNow == lead ? "unchanged" : "changed to \(leadNow ?? 0)"), \(newlyTucked) newly tucked, link button \(engine.focusedStage == nil ? "hidden" : "shown"): \(passed ? "PASS" : "FAIL")\n")
                    helper.forceTerminate()
                    exit(passed ? 0 : 1)
                }
            }
            poll()
        }
    }
}
#endif
