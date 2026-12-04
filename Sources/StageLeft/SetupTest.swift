#if DEBUG
// Debug builds only: see "Diagnostics" in the README for why.

import AppKit

/// Saves this screen setup, moves a PopTest window out of place, puts the
/// setup back and checks the window returned. Needs one copy of
/// Tools/popup-helper.swift running with `partner`.
enum SetupTest {
    static func run(setups: SetupManager) {
        func write(_ text: String) { FileHandle.standardError.write(Data(text.utf8)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "PopTest" }),
                  let element = Accessibility.allWindows(ofPID: app.processIdentifier).values.first,
                  let before = Accessibility.frame(element)
            else { write("setup test: needs a PopTest window\n"); exit(1) }

            setups.saveNow()
            write("  saved: \(setups.summary)\n")
            Accessibility.setFrame(element, before.offsetBy(dx: 120, dy: 80).insetBy(dx: 30, dy: 30))
            let moved = Accessibility.frame(element) ?? .zero
            setups.restoreNow()

            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let after = Accessibility.frame(element) ?? .zero
                let passed = after == before && moved != before
                write("  before \(before), moved to \(moved), after restore \(after): \(passed ? "PASS" : "FAIL")\n")
                exit(passed ? 0 : 1)
            }
        }
    }
}
#endif
