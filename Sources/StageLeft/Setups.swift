import AppKit

/// A window layout for each set of screens: the laptop on its own, say, and the
/// laptop at a desk with two monitors.
///
/// While a set of screens stays connected its layout is saved every few
/// seconds: each window's screen, position and size, which windows are full
/// screen, and the linked groups. When the screens change to a set with a saved
/// layout, it is put back.
///
/// Saving reads only the window server, so it costs next to nothing. Putting a
/// layout back asks each app for its windows, including those on desktops not
/// in front, and moves them through Accessibility.
final class SetupManager {
    struct SavedWindow: Codable {
        let id: CGWindowID
        let bundleID: String?
        /// For finding the window again if its app has been quit and reopened.
        let title: String
        let displayID: String
        /// Relative to the top-left corner of its screen, in Accessibility
        /// points, so it survives the screens being rearranged.
        let frame: CGRect
        let fullScreen: Bool
    }

    struct Setup: Codable {
        var windows: [SavedWindow]
        var links: [[CGWindowID]]
        var savedAt: Date
    }

    private static let storageKey = "savedSetups"
    /// How long the screens must stay as they are before saving resumes. A
    /// monitor connecting or leaving sends windows flying for a few seconds,
    /// and saving then would overwrite a good layout with the wreckage.
    private static let settleTime: TimeInterval = 8
    private static let saveInterval: TimeInterval = 10
    /// How long after the last screen change to put a layout back.
    private static let restoreDelay: TimeInterval = 3
    /// The pause for a full-screen animation to finish before the next step.
    private static let fullScreenPause: TimeInterval = 1.5

    private let prefs: Preferences
    private let engine: StageEngine
    private var setups: [String: Setup]
    private var currentKey: String
    private var screensChangedAt = Date()
    private var restoreFinishedAt = Date.distantPast
    private var isRestoring = false
    private var pendingRestore: DispatchWorkItem?
    private var timer: Timer?

    init(preferences: Preferences, engine: StageEngine) {
        prefs = preferences
        self.engine = engine
        currentKey = Self.key(for: Display.connected)
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode([String: Setup].self, from: data) {
            setups = stored
        } else {
            setups = [:]
        }
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.saveInterval, repeats: true) { [weak self] _ in
            self?.save(force: false)
        }
        timer.tolerance = 2
        self.timer = timer
    }

    /// Screens connected or disconnected. AppKit sends this several times per
    /// change; the layout is put back once they have stopped coming.
    func screensChanged() {
        screensChangedAt = Date()
        let key = Self.key(for: Display.connected)
        guard key != currentKey else { return }
        currentKey = key
        pendingRestore?.cancel()
        pendingRestore = nil
        guard prefs.remembersSetups, setups[key] != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.restore() }
        pendingRestore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay, execute: work)
    }

    func saveNow() { save(force: true) }

    func restoreNow() { restore() }

    /// For the settings window: this set of screens and when it was saved.
    var summary: String {
        let names = Display.connected.map(\.name).joined(separator: " + ")
        guard let setup = setups[currentKey] else { return "\(names): not saved yet." }
        let ago = RelativeDateTimeFormatter().localizedString(for: setup.savedAt, relativeTo: Date())
        return "\(names): \(setup.windows.count) windows, saved \(ago)."
    }

    var hasSavedLayout: Bool { setups[currentKey] != nil }

    private static func key(for displays: [Display]) -> String {
        displays.map(\.id).sorted().joined(separator: "+")
    }

    // MARK: - Saving

    private func save(force: Bool) {
        // Switched off, the saved layouts go too: they hold window titles.
        if !prefs.remembersSetups, !force {
            if !setups.isEmpty {
                setups = [:]
                UserDefaults.standard.removeObject(forKey: Self.storageKey)
            }
            return
        }
        guard !isRestoring, Accessibility.isTrusted else { return }
        let now = Date()
        if !force {
            guard now.timeIntervalSince(screensChangedAt) > Self.settleTime,
                  now.timeIntervalSince(restoreFinishedAt) > Self.settleTime
            else { return }
        }

        let displays = Display.connected
        guard Self.key(for: displays) == currentKey else { return }
        // The window server must agree on the screens too, or a change is
        // still in flight and the windows are on their way somewhere else.
        var active: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &active) == .success, Int(active) == displays.count else { return }

        let screens = displays.compactMap { display in
            display.screen.map { (display: display, frame: Geometry.axRect(fromScreen: $0.frame)) }
        }
        let fullScreenSpaces = Spaces.layout(of: displays)?.fullScreen ?? []
        let previous = setups[currentKey]
        let previousByID = Dictionary((previous?.windows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ownPID = ProcessInfo.processInfo.processIdentifier

        let listed = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] ?? []
        var alive = Set<CGWindowID>()
        var apps: [pid_t: NSRunningApplication?] = [:]
        var saved: [SavedWindow] = []
        var titles: [pid_t: [CGWindowID: String]] = [:]

        for entry in listed {
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID else { continue }
            alive.insert(id)
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"],
                  width > 80, height > 80
            else { continue }

            if apps.index(forKey: pid) == nil {
                apps.updateValue(NSRunningApplication(processIdentifier: pid), forKey: pid)
            }
            guard let app = apps[pid] ?? nil, app.activationPolicy == .regular else { continue }

            // A window on no desktop is minimised, hidden or never shown. Its
            // last saved place, if any, is kept below instead.
            guard let spaces = Spaces.spaces(of: id), !spaces.isEmpty else { continue }

            let frame = CGRect(x: x, y: y, width: width, height: height)
            guard let screen = screens.max(by: { overlap($0.frame, frame) < overlap($1.frame, frame) }),
                  overlap(screen.frame, frame) > 0
            else { continue }

            // Titles come from Accessibility, an app at a time, and only for
            // windows not seen before: they are only a fallback for matching.
            var title = previousByID[id]?.title
            if title == nil {
                if titles[pid] == nil { titles[pid] = Self.titles(ofPID: pid) }
                title = titles[pid]?[id]
            }

            saved.append(SavedWindow(
                id: id,
                bundleID: app.bundleIdentifier,
                title: title ?? "",
                displayID: screen.display.id,
                frame: frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY),
                fullScreen: !spaces.isDisjoint(with: fullScreenSpaces)))
        }

        // Windows tucked away, minimised or hidden keep their last saved place.
        let captured = Set(saved.map(\.id))
        saved += (previous?.windows ?? []).filter { alive.contains($0.id) && !captured.contains($0.id) }

        setups[currentKey] = Setup(windows: saved,
                                   links: engine.links.allGroups.map { Array($0) },
                                   savedAt: now)
        if let data = try? JSONEncoder().encode(setups) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let shared = a.intersection(b)
        return shared.isNull ? 0 : shared.width * shared.height
    }

    private static func titles(ofPID pid: pid_t) -> [CGWindowID: String] {
        var result: [CGWindowID: String] = [:]
        for element in Accessibility.windows(ofPID: pid) {
            if let id = Accessibility.windowID(element) { result[id] = Accessibility.title(element) ?? "" }
        }
        return result
    }

    // MARK: - Putting a layout back

    private struct Match {
        let saved: SavedWindow
        /// The window's number now, which differs for an app reopened since.
        let id: CGWindowID
        let element: AXUIElement
    }

    private func restore() {
        // Screens that change again mid-restore get their own turn afterwards.
        if isRestoring {
            let work = DispatchWorkItem { [weak self] in self?.restore() }
            pendingRestore = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay, execute: work)
            return
        }
        guard Accessibility.isTrusted, let setup = setups[currentKey] else { return }
        isRestoring = true
        // Staging would tuck windows away while they are being moved.
        engine.suspend()

        let displays = Display.connected
        let screens = Dictionary(uniqueKeysWithValues: displays.compactMap { display in
            display.screen.map { (display.id, Geometry.axRect(fromScreen: $0.frame)) }
        })

        // Every window of every app in the layout, wherever it is.
        let wanted = Set(setup.windows.compactMap(\.bundleID))
        var current: [CGWindowID: (element: AXUIElement, bundleID: String?)] = [:]
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isTerminated
            && app.bundleIdentifier.map(wanted.contains) == true {
            for (id, element) in Accessibility.allWindows(ofPID: app.processIdentifier) {
                current[id] = (element, app.bundleIdentifier)
            }
        }

        // The same window if it is still open; otherwise one of the same app
        // with the same title, for an app quit and reopened since.
        var matches: [Match] = []
        var newID: [CGWindowID: CGWindowID] = [:]
        var unclaimed = current
        for saved in setup.windows {
            if let found = unclaimed[saved.id], found.bundleID == saved.bundleID {
                matches.append(Match(saved: saved, id: saved.id, element: found.element))
                newID[saved.id] = saved.id
                unclaimed.removeValue(forKey: saved.id)
            }
        }
        for saved in setup.windows where newID[saved.id] == nil && !saved.title.isEmpty {
            guard let (id, found) = unclaimed.first(where: {
                $0.value.bundleID == saved.bundleID && Accessibility.title($0.value.element) == saved.title
            }) else { continue }
            matches.append(Match(saved: saved, id: id, element: found.element))
            newID[saved.id] = id
            unclaimed.removeValue(forKey: id)
        }

        engine.links.replace(with: setup.links.map { Set($0.compactMap { newID[$0] }) })

        // Only windows whose screen is connected can go back.
        matches = matches.filter { screens[$0.saved.displayID] != nil }

        // Windows tucked into one screen's strip but headed for another come
        // out first, so they can be moved and end up where they belong.
        let untucked = engine.untuck(movingTo: Dictionary(
            matches.map { ($0.id, $0.saved.displayID) }, uniquingKeysWith: { first, _ in first }))

        // First out of full screen: windows that should not be, and those
        // full screen on the wrong screen, which must leave to move.
        let leaving = matches.filter { match in
            guard Accessibility.isFullScreen(match.element) else { return false }
            return !match.saved.fullScreen || displayID(of: match.element, among: displays) != match.saved.displayID
        }
        leaving.forEach { Accessibility.setFullScreen($0.element, false) }

        // Leaving full screen and coming back from the Dock both animate.
        let pause = max(leaving.isEmpty ? 0 : Self.fullScreenPause, untucked ? 0.6 : 0)
        after(pause) { [weak self] in
            guard let self else { return }
            // Then every window that is not full screen goes to its screen,
            // position and size, including those about to go full screen.
            for match in matches where !Accessibility.isFullScreen(match.element) {
                guard let screen = screens[match.saved.displayID] else { continue }
                Accessibility.setFrame(match.element, Self.place(match.saved.frame, on: screen))
            }
            // Last into full screen, one at a time, as macOS animates each.
            let entering = matches.filter { $0.saved.fullScreen && !Accessibility.isFullScreen($0.element) }
            self.enterFullScreen(entering[...]) { [weak self] in self?.finishRestore() }
        }
    }

    private func enterFullScreen(_ remaining: ArraySlice<Match>, then done: @escaping () -> Void) {
        guard let next = remaining.first else { done(); return }
        Accessibility.setFullScreen(next.element, true)
        after(Self.fullScreenPause) { [weak self] in
            self?.enterFullScreen(remaining.dropFirst(), then: done)
        }
    }

    private func finishRestore() {
        isRestoring = false
        restoreFinishedAt = Date()
        engine.resume()
    }

    /// A saved frame on its screen now, kept inside the screen in case the
    /// screen has a different resolution than when it was saved.
    private static func place(_ saved: CGRect, on screen: CGRect) -> CGRect {
        let width = min(saved.width, screen.width)
        let height = min(saved.height, screen.height)
        let x = min(max(screen.minX + saved.minX, screen.minX), screen.maxX - width)
        let y = min(max(screen.minY + saved.minY, screen.minY), screen.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func displayID(of element: AXUIElement, among displays: [Display]) -> String? {
        Accessibility.frame(element).flatMap { Geometry.display(containing: $0, among: displays)?.id }
    }

    private func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
