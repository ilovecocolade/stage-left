<p align="center">
  <img src="docs/logo.png" width="160" alt="Stage Left icon: one window in a spotlight, three more waiting in the wings">
</p>

<h1 align="center">Stage Left</h1>

<p align="center"><strong>Stage Manager for the screens you choose — and a normal desktop on the rest.</strong></p>

macOS Stage Manager is all or nothing: switch it on and every display gets it.
Stage Left gives each screen its own setting. Stage your laptop's built-in display
while the external monitor on your desk behaves like an ordinary desktop, and
flip the whole thing on or off from Control Centre.

Stage Left is a small menu bar app written in Swift. It uses no network access
and collects nothing.

> Stage Manager is a trademark of Apple Inc. Stage Left is an independent project
> and is not affiliated with or endorsed by Apple.

## Features

- **Per-screen staging.** On a staged screen, the window you are working in stays
  put and the others are tucked into a strip at the left edge. Click one to
  bring it back. Screens you have not selected are never touched.
- **Linked windows.** Click the small link button poking out of the top-left
  corner of the window you are working in, and tick any number of other windows
  on that screen. Linked windows stay on stage together and go into the strip
  together, as one tile with their icons fanned like cards. "Unlink this window"
  keeps it on stage and sends the rest of its group to the strip.
- **A stage on every desktop.** Each desktop of a staged screen has its own
  window on stage and its own strip, so swiping between desktops swaps between
  sets of apps.
- **Saved screen setups.** Window sizes and positions, linked windows and
  full-screen apps are saved for each set of screens — the laptop on its own,
  say, and the laptop at a desk with two monitors — and put back when you plug
  in or unplug.
- **Remembers each monitor.** Settings are tied to the physical display, so a
  monitor keeps its setting when you unplug and reconnect it — even when macOS
  hands it a new ID, as it can through another port, a dock or a display
  utility. A monitor Stage Left
  has never seen starts unselected — handy if you move between desks.
- **Control Centre button.** One switch to turn staging on and off, in place of
  Apple's Stage Manager button (requires macOS 26 or later; see below).
- **Stays out of the way.** The strip hides when you reveal the desktop, never
  follows you onto another Space, and never floats over a full-screen app.
- **Optional Dock hiding.** Auto-hides the Dock while staging is on and puts your
  own setting back afterwards.
- **Scriptable.** Command-line options for Shortcuts and other automation.

## Requirements

- macOS 14 or later on a Mac with Apple silicon. Developed and tested on
  macOS 27 with two displays. The Control Centre button needs macOS 26 or later.
- **Accessibility permission**, which macOS asks for on first launch. Stage Left
  needs it to hide, minimise and restore other apps' windows, and uses it for
  nothing else. On macOS 27 its list is **System Settings → Privacy & Security →
  Device Control and Data Access**; earlier versions call it **Accessibility**.
- To build: Xcode Command Line Tools. The Control Centre button additionally
  needs a full Xcode.

## Install

1. Download the **Stage-Left** zip from the
   [latest release](https://github.com/ilovecocolade/stage-left/releases/latest)
   and open it to unzip.
2. Drag **Stage Left** into your **Applications** folder. The Control Centre
   button only works from there.
3. Open Stage Left. macOS blocks it the first time: open **System Settings →
   Privacy & Security**, find the message about Stage Left, click
   **Open Anyway** and confirm.
4. Grant **Accessibility** permission when macOS asks.

Releases are signed ad-hoc — anonymously — rather than with a paid Apple
Developer ID, so macOS cannot check who made the app or tell one release from
the next. That is why step 3 is needed. If you prefer Terminal, this does the
same:

```bash
xattr -dr com.apple.quarantine "/Applications/Stage Left.app"
```

It also means **Accessibility must be granted again after each update**: remove
Stage Left from System Settings → Privacy & Security → Device Control and Data
Access (Accessibility before macOS 27), then add it back.

Each release lists the zip's SHA-256 checksum. To check your download against
it:

```bash
shasum -a 256 ~/Downloads/Stage-Left-*.zip
```

### Build from source

```bash
git clone https://github.com/ilovecocolade/stage-left.git
cd stage-left
./build.sh
open "/Applications/Stage Left.app"
```

`build.sh` signs with the first Apple Development or Developer ID certificate in
your keychain (set `STAGELEFT_IDENTITY` to choose one), turns on the Hardened
Runtime, installs into `/Applications`, and leaves no launchable copy behind in
`build/`.

A real signing identity matters more than it looks. An ad-hoc signature changes
with every build, so macOS treats each build as a new app and silently drops the
Accessibility permission you granted. Without a certificate the app still works,
but you will have to grant the permission again after each build — and if it ever
claims to need permission you have already given, remove Stage Left from System
Settings → Privacy & Security → Device Control and Data Access (Accessibility
before macOS 27) and add it again.

`./build.sh --package` builds a release download instead of installing. It
signs ad-hoc, since a development certificate would name its owner in every
copy; strips debug information, which records the folder it was built in; and
writes the zip and its checksum to `build/release`. It needs a full Xcode.

## Using it

Open Stage Left and tick the screens to stage. From then on:

| Where | What |
|---|---|
| Menu bar icon | Master switch, screen list, bring back all windows, settings |
| Settings window | Everything above, plus Dock hiding, menu bar icon, open at login |
| Control Centre | The master switch, once added (below) |
| `⌥⌘1` … `⌥⌘9` | Stage or release that screen |
| `⌥⌘S` | Bring back every tucked window |

Opening Stage Left while it is running brings up its settings, and so does the
small gear at the foot of the strip. Either way gets you back to them if you hide
the menu bar icon.

Stage Left turns off Apple's own Stage Manager when you ask it to, and warns you
if it is on, since the two fight over the same windows.

### The Control Centre button

Open Control Centre, click **Edit Controls**, remove **Stage Manager** and add
**Stage Left**. Turn on **Open at Login** as well: the button only works while the
app is running, and shows off when it is not. The button is a single on/off switch; which screens it applies to
is chosen in the app.

### From the command line

```bash
"/Applications/Stage Left.app/Contents/MacOS/StageLeft" --toggle
```

| Option | Effect |
|---|---|
| `--on` | Stage the built-in screen only; release every external screen |
| `--off` | Stop staging everywhere and bring every window back |
| `--toggle` | Switch between the two |
| `--status` | Print the current state |
| `--unhide-all` | Unhide every hidden app — a way out if windows ever go missing |

`--on` writes the whole preset each time rather than remembering it, so it lands
the same way whatever monitor is plugged in. Put it in a Shortcut to drive
Stage Left from anywhere.

## Privacy

Stage Left makes no network connections and has no analytics. It stores its
settings in its own preferences and a lock file in
`~/Library/Application Support/Stage Left`. Saved screen setups keep each
window's app, title and place in those preferences, on this Mac only, and a
short log of screen changes (screen names and counts only) beside the lock
file; turning off "Remember each screen setup" deletes the saved layouts. It changes
two system settings, and only when asked: Apple's Stage Manager switch (when you
tell it to turn Stage Manager off) and the Dock's auto-hide (when "Hide the Dock
while staging" is on — your own value is saved and put back).

## How it works

These notes record what does and does not work on current macOS. Most of it was
found the hard way.

### Why not just use Apple's Stage Manager?

There is no per-display state to use. The `com.apple.WindowManager` preferences
hold one `GloballyEnabled` boolean, WindowManager only ever calls
`setStageManagerGloballyEnabled`, and its client API can only report an app's own
windows. So Stage Left turns Apple's version off and stages windows itself, using
the Accessibility API.

### Tucking windows away

Two mechanisms, chosen per app:

- **Hiding the app** — instant, no animation. Used when every one of the app's
  windows is on the staged screen and none of them is staying on stage.
- **Minimising the window** — costs the Dock animation, so it is the fallback
  for apps with windows on several screens. Switching the Dock's minimise effect
  to Scale in System Settings makes it quicker.

A window full screen on another Space is invisible to the first check, so an app
can be hidden along with its full-screen window. Swiping to that window
activates the app and unhides everything. While the screen shows that app full
screen, Stage Left minimises the windows it had hidden instead, out of sight,
so they are not waiting on the desktop when you swipe back.

Tried and rejected:

- **Moving windows off-screen.** macOS clamps the move so about 40 points stay
  visible; it will not let a window be lost.
- **The window server's own move.** `SLSMoveWindow` returns error 1000 for
  another app's windows.
- **Zero alpha.** `SLSSetWindowAlpha` works across processes, but an invisible
  window still takes clicks, and would be unrecoverable if Stage Left died.

Both mechanisms in use leave windows reachable from the Dock, so nothing can be
lost. `NSRunningApplication.hide()` and `unhide()` report `false` even when they
work, so Stage Left checks the real state afterwards, retries, and as a last
resort activates the app, which always brings it back into view.

### Never losing an app

A hidden app that falls out of Stage Left's records becomes invisible to
everything: the strip does not list it, the window scanner skips hidden apps, and
nothing is left to unhide it. So Stage Left keeps a separate ledger, written
straight to disk, of every app it has hidden, and on every pass brings back
anything in it that it no longer accounts for. A crash is undone at the next
launch.

macOS hides an app some time after it is asked to: at once as a rule, but Notes
can take four seconds. Until macOS says an app has finished hiding, one that is
still in view is on its way out, not brought back by you. If it was wanted back
before it had finished, it is unhidden as soon as it has. Quitting waits for
every app to be back in view, asking again for any that macOS ignored, since a
request still waiting its turn is lost.
Apps you hide yourself with ⌘H are not in the ledger and are left alone.

### Choosing what stays on stage

Turning staging on takes effect at once on every selected screen, without waiting
for a click. Each screen keeps whatever it was last used for; on a screen
Stage Left has not seen used, it keeps the frontmost window, which the window
server already tracks in stacking order. Windows brought back any other way —
the Dock, ⌘-Tab, Mission Control — drop out of the strip too.

Popups never become the stage. While focus is on a dialog, alert or floating
panel (any window whose subrole is not `AXStandardWindow`), or on an app with no
Dock icon — the Touch ID box, password prompts, menu bar apps' panels — every
stage is held as it is: nothing is brought back or tucked away until focus
returns to an ordinary window. Staging around a popup would tuck away the very
window that asked for it, and hiding the popup's own app would close it.

### A stage on every desktop

macOS has no public way to ask which desktop (Space) a screen is showing or a
window is on, so `Spaces.swift` asks the window server's private interface
(`SLSCopyManagedDisplaySpaces`, `SLSCopySpacesForWindows`), as window managers
such as yabai do. Each stage is keyed by the screen and the desktop it is
showing; a tucked window remembers the desktop it came from and is listed only
in that desktop's strip. A desktop that is closed hands its windows to the one
in front.

Hiding an app takes its windows off every desktop at once, and activating it
brings them all back. So an app with a window on another ordinary desktop is
minimised instead, though minimising cannot reach its popups, such as a browser
extension's. A full-screen window elsewhere does not stop hiding: swiping to it
brings the app back, and the rest are then minimised out of sight. If the interface is missing — a future macOS
could remove it — every lookup returns nil and each screen is a single stage, as
before.

### Saved screen setups

`Setups.swift` keys a layout by the set of connected screens, each known by its
hardware — maker, model and serial number (`Display.hardwareKey`) — because
macOS can give the same monitor a different screen ID from one connection to
the next. AirPlay and Sidecar screens are left out: a TV or iPad nearby is not
a different desk. While that set stays connected it is saved every 10 seconds, from the window server alone:
each window's screen, its frame relative to that screen, whether it is on a
full-screen Space, and the linked groups. Windows that are minimised or hidden
keep their last saved place. Saving waits until the screens have been steady for
8 seconds, and checks the window server agrees on how many there are, so
the windows macOS shuffles while a monitor comes or goes never overwrite a good
layout.

Five seconds after the screens stop changing to a set with a saved layout — long
enough for monitors on a dock to finish arriving one by one — it is put back, with staging held still meanwhile: windows tucked into the strip of a
screen they are leaving come out; windows that should not be full screen, or are
full screen on the wrong screen, leave it; every other window goes to its
screen, position and size; then the full-screen ones go back, one at
a time while macOS animates each. A Mac woken at another desk is usually still
locked, and no app says what windows it has then, so both restoring and saving
wait until it is unlocked. Windows on desktops not in front are not in
the Accessibility window list, so they are reached by asking the app for its
elements by number (`_AXUIElementCreateWithRemoteToken`), as AltTab does. A
window closed since is matched by app and title, so an app quit and reopened
mostly finds its place. macOS does not let another app move a normal window
between desktops, so that part of a layout is not restored. The layout is put
back a second time four seconds later, in case macOS was still moving windows
onto a monitor of its own accord.

A restore that leaves a window short of its place must not let the next save
overwrite that place with wherever the window ended up, or the layout would get
worse with every move. So each window's frame is noted when a restore finishes,
and while a window is still there its saved place is kept; moving or resizing
it by hand saves the new place as usual. Screen changes, restores and the first
save after each are written to `~/Library/Application Support/Stage
Left/setups.log`, with screen names and counts but no window titles.

### The strip and Spaces

The strip panel is deliberately not `.canJoinAllSpaces`, `.fullScreenAuxiliary`
or `.stationary`. The first two carried it onto every Space, including
full-screen apps; the last pinned it in place while a desktop reveal swept the
real windows away. On top of that it only shows while the window it is staged
around is on the Space in front of you. The one exception is a stage that has
emptied: if that window closes, is minimised, goes full screen or is moved to
another screen or desktop, and leaves its desktop with nothing on it, the strip
stays there as the way back.

Moving a window changes no focus, so nothing announces it. The strip's
twice-a-second refresh therefore checks that each stage's window, and the
focused one, are still on the screen they were on. If one has gone, both screens
are staged again: the one it left keeps its strip, and the one it was put on is
staged around it. While the mouse button is down the strips are left as they
are, or dragging a window across a screen would clear that screen's stage. A
desktop reveal takes windows off the screen too, but Accessibility and the
window's Space both still say it is where it was.

A panel belongs to the Space it was ordered in on, and one ordered in while a
swipe is still under way can land on the Space being left — usually a
full-screen app's, where it sits unseen. So each refresh checks that the strip is
really on screen, and moves a stranded one to the Space in front. Mission Control
also takes it off screen but leaves it on its Space, so that case is left alone.

A window coming out of full screen lands on the desktop without any change of
focus, so a Space change triggers a pass of its own: straight away, and again
0.5 and 1.5 seconds later, since macOS announces the new Space before that
window has settled.

A full-screen app is never treated as a stage: swiping to one makes it the
frontmost window on its display, which would otherwise make Stage Left adopt it.
Full screen is detected by asking the window (`AXFullScreen`) rather than
measuring it — on a notched display a full-screen window does not cover the menu
bar area, so it is never quite screen-sized.

### One copy at a time

Two copies of Stage Left, even from different folders, share preferences and fight
over the same windows, each drawing its own strip on top of the other's. The app
holds an exclusive `flock` for its lifetime; a second launch hands over to the
running copy and exits. The kernel releases the lock when the process ends, so a
crash cannot leave it stuck. Command-line options do not take the lock.

### Hiding the Dock

macOS 27 offers another app no live way to change Dock auto-hide: the private
CoreDock calls are gone, System Events accepts `set autohide of dock preferences`
but changes nothing, a synthesised ⌥⌘D has no effect, and the Dock does not
reload the preference by itself. It does read it on startup, so Stage Left writes
the setting and restarts the Dock, which blinks for about a second.

### Building the Control Centre button without an Xcode project

`build.sh` builds the WidgetKit extension by hand when a full Xcode is present
(it checks `DEVELOPER_DIR`, `Xcode.app`, then `Xcode-beta.app`). Every one of
these was needed, and most fail silently:

- **`appintentsmetadataprocessor` (Xcode only) must produce
  `Metadata.appintents`.** Without it the extension registers but never appears
  in the Control Centre gallery. The Swift compile needs `-wmo`, or no
  `.swiftconstvalues` file is written for the processor to read.
- **Link with `-e _NSExtensionMain`**, as Xcode does for every app extension.
  Otherwise Swift's `@main` runs instead of the extension runtime and
  ExtensionKit traps the moment launchd starts it, logging nothing.
- **Install to `/Applications`.** From `~/Applications` the extension is
  registered but the widget daemon never launches it.
- **Sandbox the extension.** Without the sandbox entitlement macOS will not
  register it.
- **Reach the app through Darwin notifications, not an app group.** The
  sandboxed extension cannot read the app's preferences. An app group would
  share them, but only between apps signed by a paid developer team: signed
  ad-hoc, the app's writes fail and the extension reads nothing. Instead the app
  publishes the switch as a notification's state (`notify_set_state`), which the
  extension reads instantly, and the extension posts a request to change it.
  notifyd drops the state when the app quits, so the button then reads off.

### Guarding the Accessibility permission

Stage Left needs Accessibility permission to control other apps' windows, which
makes it worth borrowing: another program running as you, without that
permission, could try to get Stage Left to act for it. Two things stop that.

- **The Hardened Runtime is on.** Without it, launching the app with
  `DYLD_INSERT_LIBRARIES` would load arbitrary code inside it, and that code would
  inherit the permission. `build.sh` signs the app and the Control Centre button
  with `--options runtime`, and neither has an entitlement that loosens it.
- **Release builds take no instructions from their environment.** The
  diagnostics below are driven by environment variables, which whoever launches
  the app controls, and some of them read window titles or un-minimise and hide
  other apps' windows. They are compiled into debug builds only.

## Diagnostics

These exist in **debug builds only**. Build one with
`STAGELEFT_CONFIGURATION=debug ./build.sh`, then launch the binary directly with
one of the variables set; output goes to standard error.

```bash
STAGELEFT_DEBUG=1 "/Applications/Stage Left.app/Contents/MacOS/StageLeft"
```

A debug build lets anything that can launch the app drive these hooks — reading
every window title, for one — so build one to investigate a problem, then go back
to a release build with a plain `./build.sh`.

| Variable | What it does |
|---|---|
| `STAGELEFT_DEBUG=1` | Reports the menu bar item, permissions and screens |
| `STAGELEFT_SELFTEST=1` | Dry run: what would be staged, moving nothing |
| `STAGELEFT_LIVETEST=1` | Stages a real screen for a moment, then restores it |
| `STAGELEFT_FSTEST=1` | Lists windows macOS reports as full screen |
| `STAGELEFT_LINKTEST=1` | Links the staged window with one from the strip, then unlinks it |
| `STAGELEFT_SETUPTEST=1` | Saves this screen setup, moves a PopTest window, restores and checks it returned; needs `Tools/popup-helper.swift partner` running |
| `STAGELEFT_POPUPTEST=1` | Checks a popup in a linked app keeps the group on stage; needs `Tools/popup-helper.swift` running |
| `STAGELEFT_PROMPTTEST=1` | Checks a popup from an app with no window on stage, or with no Dock icon, leaves the stage alone; needs `Tools/popup-helper.swift prompt` or `agent` running |
| `STAGELEFT_HIDETEST=1` | Checks an app that is slow to hide goes into the strip once and stays; needs `Tools/popup-helper.swift slow` and `partner` running |
| `STAGELEFT_MOVETEST=1` | Moves the staged window to each other screen, in one step and as a drag does, and checks the strip stays; needs `Tools/popup-helper.swift partner` and `spare` running |
| `STAGELEFT_STRIPDUMP=1` | Reports every strip tile's icon and opacity every 2s |
| `STAGELEFT_STRANDTEST=A,B` | Fault injection: hides app A (recorded) and B (not), then exits without cleaning up |
| `STAGELEFT_RESCUE=list` | Lists every minimised window |
| `STAGELEFT_RESCUE=all` | Un-minimises every window |

Quit the running copy first, or the second launch will hand over to it.

## Project layout

| Path | Responsibility |
|---|---|
| `Sources/StageLeft/StageEngine.swift` | Decides what stays on stage and what is tucked |
| `Sources/StageLeft/WindowScanner.swift` | Finds windows, stacking order, full-screen displays |
| `Sources/StageLeft/AXObserverCenter.swift` | Watches every app for window activity |
| `Sources/StageLeft/Accessibility.swift` | Wrappers over the Accessibility API |
| `Sources/StageLeft/Geometry.swift` | The AppKit ↔ Accessibility coordinate flip |
| `Sources/StageLeft/Display.swift` | Screens, identified by stable UUID |
| `Sources/StageLeft/Preferences.swift` | Per-screen and app settings |
| `Sources/StageLeft/Spaces.swift` | Which desktop each screen shows and each window is on |
| `Sources/StageLeft/Setups.swift` | Saves and restores a layout for each set of screens |
| `Sources/StageLeft/StripController.swift` | The strip of tucked windows |
| `Sources/StageLeft/MenuController.swift` | Menu bar item, hotkeys and app wiring |
| `Sources/StageLeft/SettingsWindow.swift` | The settings window |
| `Sources/StageLeft/SharedState.swift` | The master switch, and how the Control Centre button reaches it |
| `Sources/StageLeft/CommandLineInterface.swift` | `--on`, `--off`, `--toggle` and friends |
| `Sources/StageLeft/SingleInstance.swift` | Only one copy runs at a time |
| `Sources/StageLeft/DockAutohide.swift` | Optional Dock hiding |
| `Sources/StageLeft/StageManager.swift` | Reads and turns off Apple's Stage Manager |
| `Sources/StageLeft/HotKeyCenter.swift` | Global shortcuts, no extra permission needed |
| `Sources/StageLeft/*Test.swift`, `Rescue.swift`, `FullScreenSurvey.swift` | Diagnostics above |
| `Extension/` | The Control Centre button |
| `Tools/make-icon.swift` | Draws the app icon: `swift Tools/make-icon.swift` |
| `Tools/popup-helper.swift` | Stand-in app that opens a popup, for the popup, prompt and setup checks |

## Licence

MIT — see [LICENSE](LICENSE).
