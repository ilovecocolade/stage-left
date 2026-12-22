import AppKit
import Carbon.HIToolbox
import ServiceManagement
import WidgetKit

final class MenuController: NSObject, NSMenuDelegate {
    private let prefs = Preferences()
    private lazy var engine = StageEngine(preferences: prefs)
    private let strip = StripController()
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var displays: [Display] = []
    private var revealTimer: Timer?
    private var spaceRechecks: [DispatchWorkItem] = []
    private var pendingScreenPass: DispatchWorkItem?
    private let settings = SettingsWindowController()
    private let dock = DockController()
    private let linkButton = LinkButtonController()
    private lazy var setups = SetupManager(preferences: prefs, engine: engine)

    private static let hotKeyDigits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                                       kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    func start() {
        menu.delegate = self
        menu.autoenablesItems = false
        updateMenuBarPresence()

        engine.onStateChange = { [weak self] in
            self?.refreshStrips()
            self?.refreshIcon()
            self?.updateDock()
        }
        strip.onSelect = { [weak self] id in self?.bringBack(id) }
        strip.groupKey = { [weak self] id in self?.engine.links.groupKey(of: id) }
        linkButton.choices = { [weak self] id in self?.linkChoices(for: id) ?? [] }
        linkButton.onToggle = { [weak self] other, window in self?.engine.toggleLink(other, with: window) }
        linkButton.onUnlink = { [weak self] window in self?.engine.unlink(window) }
        strip.onSettings = { [weak self] in self?.showSettings() }

        registerHotKeys()
        reloadDisplays()
        #if DEBUG
        logDiagnosticsIfRequested()
        if ProcessInfo.processInfo.environment["STAGELEFT_SELFTEST"] != nil { SelfTest.run() }
        #endif

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // The command line and the settings window flip the master switch in
        // the preferences, then announce it.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(sharedStateChanged),
            name: SharedState.changed, object: nil)

        // The Control Centre button is sandboxed away from the preferences, so
        // it asks instead, and reads back what publishControlState reports.
        SharedState.onRequest { [weak self] on in
            SharedState.isStaging = on
            self?.sharedStateChanged()
        }
        publishControlState()

        // A second launch hands over to this one rather than running alongside.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(showSettings),
            name: SharedState.showSettings, object: nil)

        // Swiping between Spaces must take the strip away immediately, not at
        // the next poll half a second later.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        defer { updateDock() }

        setups.start()
        if Accessibility.isTrusted {
            engine.start()
            #if DEBUG
            runDiagnosticHooks()
            #endif
        } else {
            // Ask on first launch; the engine starts by itself once granted.
            Accessibility.requestPermission()
            waitForPermission()
        }
        refreshIcon()
    }

    func shutDown() {
        dock.apply(active: false)
        engine.stop()
        strip.hideAll()
        linkButton.hide()
        HotKeyCenter.shared.unregisterAll()
    }

    /// Accessibility is granted outside the app, so watch for it rather than
    /// making the user relaunch.
    private func waitForPermission() {
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard Accessibility.isTrusted else { return }
            timer.invalidate()
            self.engine.start()
            self.refreshIcon()
        }
    }

    // MARK: - Settings

    /// Creates or removes the menu bar item to match the preference. The item
    /// must be created after NSApplication is running, or the menu bar
    /// silently drops it.
    private func updateMenuBarPresence() {
        if prefs.showsMenuBarIcon {
            guard statusItem == nil else { refreshIcon(); return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.isVisible = true
            item.menu = menu
            item.button?.toolTip = "Stage Left — Stage Manager per screen"
            statusItem = item
            refreshIcon()
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc func showSettings() {
        settings.show(SettingsWindowController.Actions(
            preferences: prefs,
            displays: { Display.connected },
            changed: { [weak self] in
                guard let self else { return }
                self.reloadDisplays()
                self.updateMenuBarPresence()
                if !self.engine.isRunning, Accessibility.isTrusted { self.engine.start() }
                self.engine.evaluate()
                self.refreshIcon()
                self.publishControlState()
            },
            restoreAll: { [weak self] in self?.restoreEverything() },
            tuckedCount: { [weak self] in self?.engine.tuckedCount ?? 0 },
            setupSummary: { [weak self] in self?.setups.summary ?? "" },
            hasSavedSetup: { [weak self] in self?.setups.hasSavedLayout ?? false },
            saveSetup: { [weak self] in self?.setups.saveNow() },
            restoreSetup: { [weak self] in self?.setups.restoreNow() }))
    }

    // MARK: - State

    private func reloadDisplays() {
        displays = Display.connected
    }

    /// Full screen comes and goes with the Space. A window leaving full screen
    /// lands on the desktop without any change of focus, so nothing else would
    /// stage it, and macOS announces the new Space before that window has
    /// settled: stage now, and again once it has.
    @objc private func spaceChanged() {
        // The pass ends by refreshing the strips with what it has just read.
        // Refreshing them first would act on full-screen state from before the
        // change, and could pull the strip onto a full-screen app's Space.
        engine.evaluate()
        spaceRechecks.forEach { $0.cancel() }
        spaceRechecks = [0.5, 1.5].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.engine.evaluate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    /// A monitor connecting, disconnecting or waking. AppKit posts this from
    /// inside the display reconfiguration, usually twice, while every app is
    /// re-laying out its windows. Update the screen list at once, but stage
    /// once things have settled, in a single pass.
    @objc private func screensChanged() {
        reloadDisplays()
        refreshIcon()
        setups.screensChanged()
        pendingScreenPass?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.engine.evaluate() }
        pendingScreenPass = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private var managedDisplays: [Display] {
        SharedState.isStaging ? displays.filter { prefs.state(for: $0) } : []
    }

    @objc private func sharedStateChanged() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STAGELEFT_DEBUG"] != nil {
            FileHandle.standardError.write(Data(
                "staging switched \(SharedState.isStaging ? "on" : "off")\n".utf8))
        }
        #endif
        engine.evaluate()
        refreshIcon()
        publishControlState()
    }

    @objc private func toggleStaging() {
        SharedState.isStaging.toggle()
        sharedStateChanged()
    }

    /// Keeps the Control Centre button in step, wherever the change came from.
    /// Control Centre buttons only exist on macOS 26 and later; everything else
    /// in the app works without them.
    private func publishControlState() {
        SharedState.publish(SharedState.isStaging)
        if #available(macOS 26.0, *) {
            ControlCenter.shared.reloadControls(ofKind: SharedState.controlKind)
        }
    }

    /// Runs twice a second while anything is tucked, so it asks the window
    /// server once and, as a rule, no app anything. Full-screen state comes
    /// from the last pass or Space change; with `verifyingNewStrips` set it is
    /// re-read only when a strip is about to appear or a staged screen is
    /// showing a full-screen app.
    private func refreshStrips(verifyingNewStrips: Bool = false) {
        let displays = managedDisplays
        guard !displays.isEmpty, engine.tuckedCount > 0 else {
            strip.update([], onScreen: [])
            watchForDesktopReveal(active: false)
            updateLinkButton(WindowScanner.snapshot())
            return
        }
        let snapshot = WindowScanner.snapshot()
        defer { updateLinkButton(snapshot) }
        // Each desktop has its own strip: after a swipe, list the new one's.
        engine.refreshSpaces()
        if verifyingNewStrips, engine.restageIfMoved(in: snapshot, among: self.displays) { return }

        // Show a strip only where its own stage is: beside the window it is
        // staged around, while that window is on the desktop in front of you,
        // and not while a desktop reveal has swept the windows aside. If that
        // window has left — closed, gone full screen, or moved to another
        // screen — with nothing to take its place, the strip is the only way
        // back to the rest.
        func stages() -> [(display: Display, windows: [TuckedWindow])] {
            let showing = snapshot.displaysShowingWindows(among: displays)
            return displays
                .filter { display in
                    guard !engine.fullScreenDisplays.contains(display.id) else { return false }
                    if engine.isEmptied(display) { return true }
                    let leadOnScreen = engine.leadWindow(on: display)
                        .map { snapshot.onScreenIDs.contains($0) } ?? false
                    return leadOnScreen && showing.contains(display.id)
                }
                .map { (display: $0, windows: engine.tuckedWindows(on: $0)) }
        }

        var contents = stages()
        // Re-read full screen while a reading could be stale in a way that
        // matters: one from before a full-screen app took over must never open
        // or move a strip on top of it, and one from before it left must not
        // keep the strip away. Otherwise the tick asks no app anything.
        let flagged = displays.contains { engine.fullScreenDisplays.contains($0.id) }
        if verifyingNewStrips, flagged || contents.contains(where: {
            $0.display.screen != nil && !$0.windows.isEmpty
                && strip.needsOrdering(on: $0.display.id, onScreen: snapshot.onScreenIDs)
        }) {
            engine.refreshFullScreen(using: snapshot)
            contents = stages()
        }
        strip.update(contents, onScreen: snapshot.onScreenIDs)
        watchForDesktopReveal(active: true)
    }

    /// The link button goes on the focused window while it is the stage of a
    /// staged screen in front of you, and not during a desktop reveal.
    private func updateLinkButton(_ snapshot: WindowScanner.Snapshot) {
        guard prefs.showsLinkButton, engine.isRunning, let stage = engine.focusedStage,
              !engine.fullScreenDisplays.contains(stage.display.id),
              snapshot.onScreenIDs.contains(stage.window.id),
              snapshot.displaysShowingWindows(among: [stage.display]).contains(stage.display.id)
        else { linkButton.hide(); return }
        linkButton.show(on: stage.window, linked: engine.links.isLinked(stage.window.id))
    }

    /// The other windows on the screen, ticked when linked to this one.
    private func linkChoices(for window: CGWindowID) -> [LinkChoice] {
        let group = engine.links.group(of: window)
        return engine.linkCandidates(for: window).map { candidate in
            let label = candidate.title.isEmpty || candidate.title == candidate.appName
                ? candidate.appName : "\(candidate.appName) — \(candidate.title)"
            return LinkChoice(id: candidate.id, pid: candidate.pid, label: label,
                              linked: group.contains(candidate.id))
        }
    }

    /// Revealing the desktop raises no notification of its own, so poll while
    /// anything is tucked on a managed screen. Each tick is one window-server
    /// query, which keeps it near-free.
    private func watchForDesktopReveal(active: Bool) {
        if active, revealTimer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.refreshStrips(verifyingNewStrips: true)
            }
            timer.tolerance = 0.1
            revealTimer = timer
        } else if !active {
            revealTimer?.invalidate()
            revealTimer = nil
        }
    }

    /// The Dock hides only while staging is genuinely doing something.
    private func updateDock() {
        dock.apply(active: prefs.hidesDockWhileStaging && engine.isRunning && !managedDisplays.isEmpty)
    }

    private func refreshIcon() {
        let active = engine.isRunning && !managedDisplays.isEmpty
        let symbol = active ? "rectangle.stack.fill" : "rectangle.stack"
        let image = NSImage(systemSymbolName: symbol,
                            accessibilityDescription: active ? "Staging windows" : "Idle")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    // MARK: - Actions

    private func bringBack(_ id: CGWindowID) {
        engine.bringBack(id)
        // Activation is asynchronous, so let focus settle before restaging.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.engine.evaluate() }
    }

    @objc private func screenClicked(_ sender: NSMenuItem) {
        guard sender.tag < displays.count else { return }
        let display = displays[sender.tag]
        prefs.setState(!prefs.state(for: display), for: display)

        if !engine.isRunning, Accessibility.isTrusted { engine.start() }
        engine.evaluate()
        refreshIcon()
        publishControlState()
    }

    @objc private func toggleGrouping() {
        prefs.groupsByApp.toggle()
        engine.evaluate()
    }

    @objc private func restoreEverything() {
        engine.restoreAll()
        refreshStrips()
    }

    @objc private func grantAccessibility() {
        Accessibility.requestPermission()
        Accessibility.openSettings()
        waitForPermission()
    }

    @objc private func disableAppleStageManager() {
        StageManager.setEnabled(false)
        engine.evaluate()
    }

    // MARK: - Hotkeys

    private func registerHotKeys() {
        HotKeyCenter.shared.register(keyCode: kVK_ANSI_S) { [weak self] in
            self?.restoreEverything()
        }
        for (index, key) in Self.hotKeyDigits.enumerated() {
            HotKeyCenter.shared.register(keyCode: key) { [weak self] in
                guard let self else { return }
                self.reloadDisplays()
                guard index < self.displays.count else { return }
                let item = NSMenuItem()
                item.tag = index
                self.screenClicked(item)
            }
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        reloadDisplays()
        rebuild(menu)
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        if !Accessibility.isTrusted {
            menu.addItem(warning("Stage Left needs Accessibility permission",
                                 action: #selector(grantAccessibility)))
            menu.addItem(.separator())
        }

        if StageManager.isEnabled {
            menu.addItem(warning("Apple's Stage Manager is on and will fight this — turn it off",
                                 action: #selector(disableAppleStageManager)))
            menu.addItem(.separator())
        }

        let master = NSMenuItem(title: SharedState.isStaging ? "Staging Is On" : "Staging Is Off",
                                action: #selector(toggleStaging), keyEquivalent: "")
        master.state = SharedState.isStaging ? .on : .off
        master.target = self
        master.toolTip = "Turns staging on or off for the screens ticked below"
        menu.addItem(master)
        menu.addItem(.separator())

        menu.addItem(header("Stage these screens"))
        for (index, display) in displays.enumerated() {
            let managed = prefs.state(for: display)
            let tuckedCount = managed ? engine.tuckedWindows(on: display).count : 0
            var title = display.name
            if managed, tuckedCount > 0 { title += "  (\(tuckedCount) tucked)" }

            let item = NSMenuItem(title: title,
                                  action: #selector(screenClicked(_:)),
                                  keyEquivalent: index < 9 ? String(index + 1) : "")
            item.keyEquivalentModifierMask = [.option, .command]
            item.state = managed ? .on : .off
            item.target = self
            item.tag = index
            item.toolTip = display.isBuiltin ? "Built-in display" : "External display"
            menu.addItem(item)
        }

        let offline = prefs.remembered(excluding: displays)
        if !offline.isEmpty {
            menu.addItem(.separator())
            menu.addItem(header("Not connected"))
            for screen in offline {
                let item = NSMenuItem(title: screen.name, action: #selector(forgetScreen(_:)), keyEquivalent: "")
                item.state = screen.enabled ? .on : .off
                item.target = self
                item.representedObject = screen.id
                item.toolTip = "Setting remembered for when this screen returns. Click to forget it."
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        let grouping = NSMenuItem(title: "Keep an App's Windows Together",
                                  action: #selector(toggleGrouping), keyEquivalent: "")
        grouping.state = prefs.groupsByApp ? .on : .off
        grouping.target = self
        menu.addItem(grouping)

        let restore = NSMenuItem(title: "Bring Back All Windows",
                                 action: #selector(restoreEverything), keyEquivalent: "s")
        restore.keyEquivalentModifierMask = [.option, .command]
        restore.target = self
        restore.isEnabled = engine.tuckedCount > 0
        menu.addItem(restore)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        menu.addItem(login)

        let quit = NSMenuItem(title: "Quit Stage Left", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return item
    }

    private func warning(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        return item
    }

    @objc private func forgetScreen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        prefs.forget(id)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert(error: error)
            alert.messageText = "Could not change the login item"
            alert.runModal()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    #if DEBUG
    // Everything below reads the process environment, which whoever launches the
    // app controls, and acts under the app's Accessibility permission — reading
    // window titles, un-minimising and hiding other apps' windows. That must
    // never be reachable in a release build, so none of it is compiled there.

    private func runDiagnosticHooks() {
        // The checks finish with exit(), which skips the usual shutdown. Put
        // every tucked window back first, or the apps this copy hid stay
        // hidden where the installed app cannot see them.
        DiagnosticShutdown.controller = self
        atexit { DiagnosticShutdown.controller?.shutDown() }

        let environment = ProcessInfo.processInfo.environment
        if environment["STAGELEFT_LIVETEST"] != nil { LiveTest.run(engine: engine, preferences: prefs) }
        if let argument = environment["STAGELEFT_RESCUE"] { Rescue.run(argument: argument) }
        if environment["STAGELEFT_FSTEST"] != nil { FullScreenSurvey.run() }
        if environment["STAGELEFT_LINKTEST"] != nil { LinkTest.run(engine: engine) }
        if environment["STAGELEFT_POPUPTEST"] != nil { PopupTest.run(engine: engine) }
        if environment["STAGELEFT_SETUPTEST"] != nil { SetupTest.run(setups: setups) }
        if environment["STAGELEFT_PROMPTTEST"] != nil { PromptTest.run(engine: engine) }
        if environment["STAGELEFT_HIDETEST"] != nil { HideTest.run(engine: engine) }
        if environment["STAGELEFT_MOVETEST"] != nil { MoveTest.run(engine: engine, preferences: prefs) }
        if let target = environment["STAGELEFT_STRANDTEST"] { StrandTest.run(appNamed: target) }
        if environment["STAGELEFT_STRIPDUMP"] != nil {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                guard let self else { return }
                FileHandle.standardError.write(Data("strip:\n\(self.strip.report())\n".utf8))
            }
        }
    }

    private func desktopsReport() -> String {
        guard let layout = Spaces.layout(of: displays) else { return "unreadable, one stage per screen" }
        return displays.map { display in
            let shown = layout.current[display.id].map(String.init) ?? "?"
            let count = layout.ordered[display.id]?.count ?? 0
            return "\(display.name) showing \(shown) of \(count)"
        }.joined(separator: ", ")
    }

    private func fullScreenReport() -> String {
        let all = Display.connected
        let full = WindowScanner.displaysWithFullScreenWindow(among: all)
        return full.isEmpty ? "none" : all.filter { full.contains($0.id) }.map(\.name).joined(separator: ", ")
    }

    /// Run with STAGELEFT_DEBUG=1 to confirm the app came up healthy.
    private func logDiagnosticsIfRequested() {
        guard ProcessInfo.processInfo.environment["STAGELEFT_DEBUG"] != nil else { return }
        let report = """
            Stage Left diagnostics
              statusItem: \(statusItem == nil ? "MISSING" : "created")
              button width: \(statusItem?.button?.frame.width.description ?? "n/a")
              accessibility: \(Accessibility.isTrusted ? "granted" : "NOT GRANTED")
              apple stage manager: \(StageManager.isEnabled ? "ON (conflicts)" : "off")
              staging master switch: \(SharedState.isStaging ? "on" : "off")
              full-screen displays: \(fullScreenReport())
              desktops: \(desktopsReport())
              screens: \(displays.map { "\($0.name)=\(prefs.state(for: $0) ? "managed" : "free")" }.joined(separator: ", "))

            """
        FileHandle.standardError.write(Data(report.utf8))
    }
    #endif
}

#if DEBUG
/// Reached from an exit handler, which cannot capture anything.
private enum DiagnosticShutdown {
    static weak var controller: MenuController?
}
#endif
