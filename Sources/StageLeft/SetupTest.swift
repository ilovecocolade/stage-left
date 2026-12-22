#if DEBUG
// Debug builds only: see "Diagnostics" in the README for why.

import AppKit

/// Saves this screen setup, moves a PopTest window out of place, puts the
/// setup back and checks the window returned — not before the Mac is
/// unlocked, when apps start answering again. Then checks that a window a
/// restore could not move keeps its saved place when the layout is next saved,
/// until it is moved by hand. Needs one copy of Tools/popup-helper.swift
/// running with `partner`.
enum SetupTest {
    static func run(setups: SetupManager) {
        func write(_ text: String) { FileHandle.standardError.write(Data(text.utf8)) }
        func after(_ seconds: Double, _ work: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        after(1) {
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "PopTest" }),
                  let (id, element) = Accessibility.allWindows(ofPID: app.processIdentifier).first,
                  let before = Accessibility.frame(element)
            else { write("setup test: needs a PopTest window\n"); exit(1) }
            write("  setup key: \(setups.debugKey)\n")

            setups.saveNow()
            write("  saved: \(setups.summary)\n")
            Accessibility.setFrame(element, before.offsetBy(dx: 120, dy: 80).insetBy(dx: 30, dy: 30))
            let moved = Accessibility.frame(element) ?? .zero
            let started = Date()
            SetupManager.debugLocked = true
            setups.restoreNow()

            // Locked: nothing is put back, and the layout is not saved over.
            var waited = false
            after(1.5) {
                setups.debugSaveAsSettled()
                waited = Accessibility.frame(element) == moved && setups.debugSavedFrame(of: id) == before
                write("  while locked: \(waited ? "left alone, saved place kept — PASS" : "touched — FAIL")\n")
                SetupManager.debugLocked = false
            }

            // Saving waits for a restore to finish, so the checks do too.
            func whenRestored(_ work: @escaping () -> Void) {
                if !setups.debugIsRestoring || Date().timeIntervalSince(started) > 30 { work(); return }
                after(0.25) { whenRestored(work) }
            }
            // The window list, which saving reads, catches up with a move a
            // moment after the window itself.
            func move(to frame: CGRect, then work: @escaping (CGRect) -> Void) {
                Accessibility.setFrame(element, frame)
                after(0.5) { work(Accessibility.frame(element) ?? .zero) }
            }

            whenRestored {
                write("  restored after \(String(format: "%.1f", Date().timeIntervalSince(started))) s, both passes\n")
                let returned = Accessibility.frame(element) ?? .zero
                let restored = returned == before && moved != before
                write("  before \(before), moved to \(moved), after restore \(returned): \(restored ? "PASS" : "FAIL")\n")

                // A restore that could not move the window: it stays put.
                move(to: before.offsetBy(dx: 90, dy: 60)) { stuck in
                    setups.debugMarkRestored()
                    setups.debugSaveAsSettled()
                    let kept = setups.debugSavedFrame(of: id) == before
                    write("  not moved since a restore, at \(stuck): saved place \(kept ? "kept — PASS" : "lost — FAIL")\n")

                    // Moved by hand afterwards: the new place is saved.
                    move(to: before.offsetBy(dx: 150, dy: 40)) { byHand in
                        setups.debugSaveAsSettled()
                        let updated = setups.debugSavedFrame(of: id) == byHand
                        write("  then moved by hand to \(byHand): \(updated ? "new place saved — PASS" : "not saved — FAIL")\n")
                        exit(waited && restored && kept && updated ? 0 : 1)
                    }
                }
            }
        }
    }
}
#endif
