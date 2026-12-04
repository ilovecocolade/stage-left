// Stand-in app for Stage Left's popup diagnostics. Build:
//   swiftc Tools/popup-helper.swift -o /tmp/PopTest
//
//   PopTest partner   a plain window titled "PopTest Partner"
//   PopTest panel     a window titled "PopTest Main" that opens a dialog after 7 seconds
//   PopTest window    the same, but the popup is a full window
//   PopTest prompt    no window of its own, just a dialog after 3 seconds, like a
//                     password manager's popup
//   PopTest agent     the same from an app with no Dock icon, like the system's
//                     Touch ID box
import AppKit

let mode = CommandLine.arguments.dropFirst().first ?? "panel"
let promptOnly = mode == "prompt" || mode == "agent"
let app = NSApplication.shared
app.setActivationPolicy(mode == "agent" ? .accessory : .regular)

if !promptOnly {
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    window.title = mode == "partner" ? "PopTest Partner" : "PopTest Main"
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
}

var popup: NSWindow?
if mode != "partner" {
    DispatchQueue.main.asyncAfter(deadline: .now() + (promptOnly ? 3 : 7)) {
        let rect = NSRect(x: 300, y: 300, width: 300, height: 160)
        popup = mode == "window"
            ? NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                       backing: .buffered, defer: false)
            : NSPanel(contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        popup?.title = promptOnly ? "Sign in" : "Your token"
        popup?.isReleasedWhenClosed = false
        // A panel otherwise vanishes while its app is not the active one.
        (popup as? NSPanel)?.hidesOnDeactivate = false
        if promptOnly { popup?.center() }
        popup?.makeKeyAndOrderFront(nil)
    }
}
app.run()
