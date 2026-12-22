import AppKit

/// A window layout for each set of screens: the laptop on its own, say, and the
/// laptop at a desk with two monitors.
///
/// While a set of screens stays connected its layout is saved every few
/// seconds: each window's screen, position and size, which windows are full
/// screen, and the linked groups. When the screens change to a set with a saved
/// layout, it is put back.
///
/// Screens are known by their hardware — maker, model and serial number —
/// rather than the ID macOS gives them, which can change from one plugging-in
/// to the next. AirPlay and Sidecar screens are left out: a TV or an iPad
/// nearby does not make a different desk.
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
        /// The screen, by its lasting name within the setup (`screenKeys`).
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
    /// 2: setups and their windows name screens by hardware, not by screen ID.
    private static let formatKey = "savedSetupsFormat"
    /// How long the screens must stay as they are before saving resumes. A
    /// monitor connecting or leaving sends windows flying for a few seconds,
    /// and saving then would overwrite a good layout with the wreckage.
    private static let settleTime: TimeInterval = 8
    private static let saveInterval: TimeInterval = 10
    /// How long after the last screen change to put a layout back. Monitors on
    /// a dock, or with a display utility fixing their settings, can arrive one
    /// at a time a few seconds apart; restoring in between would put back the
    /// layout of a half-connected desk.
    private static let restoreDelay: TimeInterval = 5
    /// macOS can still be moving windows onto a monitor after it has
    /// connected, so the layout is put back a second time this much later.
    private static let secondPassDelay: TimeInterval = 4
    /// How often to look whether the Mac has been unlocked, while a layout
    /// waits for that to be put back.
    private static let unlockCheck: TimeInterval = 1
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
    /// Each window's frame just after the layout was put back. A window still
    /// there is one the restore could not move, or that has not been touched
    /// since; its saved place is kept rather than overwritten with where it
    /// happens to be. Moving or resizing it saves the new place as usual.
    private var restoredFrames: [CGWindowID: CGRect] = [:]
    /// Whether the next save should be logged: the first after a change.
    private var logNextSave = true

    init(preferences: Preferences, engine: StageEngine) {
        prefs = preferences
        self.engine = engine
        let displays = Display.connected
        currentKey = Self.key(for: displays)
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode([String: Setup].self, from: data) {
            setups = stored
        } else {
            setups = [:]
        }
        if UserDefaults.standard.integer(forKey: Self.formatKey) < 2 { convertToHardwareNames(displays) }
        SetupLog.write("started: \(Self.describe(displays))")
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
        let displays = Display.connected
        let key = Self.key(for: displays)
        guard key != currentKey else { return }
        currentKey = key
        restoredFrames = [:]
        logNextSave = true
        pendingRestore?.cancel()
        pendingRestore = nil
        let known = setups[key] != nil
        SetupLog.write("screens changed: \(Self.describe(displays)); \(known ? "saved layout found" : "no saved layout")")
        guard prefs.remembersSetups, known else { return }
        schedule(after: Self.restoreDelay) { [weak self] in self?.restore(pass: 1) }
    }

    /// The user's own Save: everything as it is now, nothing held back.
    func saveNow() {
        restoredFrames = [:]
        logNextSave = true
        save(force: true)
    }

    func restoreNow() { restore(pass: 1) }

    /// For the settings window: this set of screens and when it was saved.
    var summary: String {
        let names = Display.connected.filter { !$0.isTransient }.map(\.name).joined(separator: " + ")
        guard let setup = setups[currentKey] else { return "\(names): not saved yet." }
        let ago = RelativeDateTimeFormatter().localizedString(for: setup.savedAt, relativeTo: Date())
        return "\(names): \(setup.windows.count) windows, saved \(ago)."
    }

    var hasSavedLayout: Bool { setups[currentKey] != nil }

    // MARK: - Naming screens

    /// Each screen's lasting name within a setup, by display ID: its hardware,
    /// numbered left to right when two identical monitors share it. AirPlay
    /// and Sidecar screens have none.
    private static func screenKeys(_ displays: [Display]) -> [String: String] {
        var keys: [String: String] = [:]
        let physical = displays.filter { !$0.isTransient }
        for (hardware, same) in Dictionary(grouping: physical, by: \.hardwareKey) {
            if same.count == 1 { keys[same[0].id] = hardware; continue }
            let leftToRight = same.sorted { ($0.screen?.frame.minX ?? 0) < ($1.screen?.frame.minX ?? 0) }
            for (index, display) in leftToRight.enumerated() { keys[display.id] = "\(hardware)#\(index + 1)" }
        }
        return keys
    }

    private static func key(for displays: [Display]) -> String {
        screenKeys(displays).values.sorted().joined(separator: "+")
    }

    private static func describe(_ displays: [Display]) -> String {
        displays.map { "\($0.name) [\($0.id.prefix(8)) \($0.hardwareKey)\($0.isTransient ? " AirPlay" : "")]" }
            .joined(separator: ", ")
    }

    /// Layouts saved before screens were known by hardware named them by
    /// screen ID. Those IDs whose hardware is known now — the screens
    /// connected, and any recorded since — are renamed; the rest are left,
    /// and simply never match again.
    private func convertToHardwareNames(_ displays: [Display]) {
        var rename = prefs.hardware
        for (id, key) in Self.screenKeys(displays) { rename[id] = key }
        var converted: [String: Setup] = [:]
        for (key, setup) in setups {
            let newKey = key.split(separator: "+").map { rename[String($0)] ?? String($0) }.sorted()
                .joined(separator: "+")
            var renamed = setup
            renamed.windows = setup.windows.map { window in
                SavedWindow(id: window.id, bundleID: window.bundleID, title: window.title,
                            displayID: rename[window.displayID] ?? window.displayID,
                            frame: window.frame, fullScreen: window.fullScreen)
            }
            // Two old setups can turn out to be one desk: keep the newer.
            if let other = converted[newKey], other.savedAt > renamed.savedAt { continue }
            converted[newKey] = renamed
        }
        setups = converted
        store()
        UserDefaults.standard.set(2, forKey: Self.formatKey)
        SetupLog.write("named \(converted.count) saved layouts by screen hardware")
    }

    private func store() {
        if let data = try? JSONEncoder().encode(setups) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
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
            // Never save over a layout that is still waiting to be put back.
            guard pendingRestore == nil, !Self.isLocked,
                  now.timeIntervalSince(screensChangedAt) > Self.settleTime,
                  now.timeIntervalSince(restoreFinishedAt) > Self.settleTime
            else { return }
        }

        let displays = Display.connected
        guard Self.key(for: displays) == currentKey else { return }
        // The window server must agree on the screens too, or a change is
        // still in flight and the windows are on their way somewhere else.
        var active: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &active) == .success, Int(active) == displays.count else { return }

        let keys = Self.screenKeys(displays)
        let screens = displays.compactMap { display -> (key: String, frame: CGRect)? in
            guard let key = keys[display.id], let screen = display.screen else { return nil }
            return (key, Geometry.axRect(fromScreen: screen.frame))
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
        var heldBack = 0

        for entry in listed {
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID else { continue }
            alive.insert(id)
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let frame = Self.bounds(of: entry), frame.width > 80, frame.height > 80
            else { continue }

            if apps.index(forKey: pid) == nil {
                apps.updateValue(NSRunningApplication(processIdentifier: pid), forKey: pid)
            }
            guard let app = apps[pid] ?? nil, app.activationPolicy == .regular else { continue }

            // A window on no desktop is minimised, hidden or never shown. Its
            // last saved place, if any, is kept below instead.
            guard let spaces = Spaces.spaces(of: id), !spaces.isEmpty else { continue }

            // Untouched since the layout was put back: keep its saved place.
            if let restored = restoredFrames[id] {
                if Self.same(restored, frame), let kept = previousByID[id] {
                    saved.append(kept)
                    heldBack += 1
                    continue
                }
                restoredFrames[id] = nil
            }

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
                displayID: screen.key,
                frame: frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY),
                fullScreen: !spaces.isDisjoint(with: fullScreenSpaces)))
        }

        // Windows tucked away, minimised or hidden keep their last saved place.
        let captured = Set(saved.map(\.id))
        saved += (previous?.windows ?? []).filter { alive.contains($0.id) && !captured.contains($0.id) }

        setups[currentKey] = Setup(windows: saved,
                                   links: engine.links.allGroups.map { Array($0) },
                                   savedAt: now)
        store()
        if logNextSave {
            logNextSave = false
            SetupLog.write("saved \(saved.count) windows and \(engine.links.allGroups.count) groups"
                + (heldBack > 0 ? "; kept the saved place of \(heldBack) not moved since the restore" : ""))
        }
    }

    private static func bounds(of entry: [String: Any]) -> CGRect? {
        guard let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
              let x = bounds["X"], let y = bounds["Y"],
              let width = bounds["Width"], let height = bounds["Height"]
        else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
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

    /// Whether the Mac is locked. No app will say what windows it has then, so
    /// a restore would find nothing to put back.
    private static var isLocked: Bool {
        #if DEBUG
        if debugLocked { return true }
        #endif
        return (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func restore(pass: Int) {
        // Screens that change again mid-restore get their own turn afterwards,
        // and a Mac woken at another desk is usually still locked.
        if isRestoring || Self.isLocked {
            schedule(after: isRestoring ? Self.restoreDelay : Self.unlockCheck) { [weak self] in
                self?.restore(pass: pass)
            }
            return
        }
        guard Accessibility.isTrusted, let setup = setups[currentKey] else { return }
        let key = currentKey
        isRestoring = true
        // Staging would tuck windows away while they are being moved.
        engine.suspend()

        let displays = Display.connected
        let keys = Self.screenKeys(displays)
        var screens: [String: (display: Display, frame: CGRect)] = [:]
        for display in displays {
            guard let key = keys[display.id], let screen = display.screen else { continue }
            screens[key] = (display, Geometry.axRect(fromScreen: screen.frame))
        }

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
        let byID = matches.count
        for saved in setup.windows where newID[saved.id] == nil && !saved.title.isEmpty {
            guard let (id, found) = unclaimed.first(where: {
                $0.value.bundleID == saved.bundleID && Accessibility.title($0.value.element) == saved.title
            }) else { continue }
            matches.append(Match(saved: saved, id: id, element: found.element))
            newID[saved.id] = id
            unclaimed.removeValue(forKey: id)
        }

        // A group keeps every member still open, found just now or not: a
        // window's number lasts as long as the window, and one this restore
        // could not reach in time is no reason to break up its group.
        let open = Set((CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        let groups = setup.links
            .map { Set($0.compactMap { newID[$0] ?? (open.contains($0) ? $0 : nil) }) }
            .filter { $0.count > 1 }
        engine.links.replace(with: groups)

        // Only windows whose screen is connected can go back.
        matches = matches.filter { screens[$0.saved.displayID] != nil }
        func target(_ match: Match) -> Display? { screens[match.saved.displayID]?.display }

        // Windows tucked into one screen's strip but headed for another come
        // out first, so they can be moved and end up where they belong.
        let untucked = engine.untuck(movingTo: Dictionary(
            matches.compactMap { match in target(match).map { (match.id, $0.id) } },
            uniquingKeysWith: { first, _ in first }))

        // First out of full screen: windows that should not be, and those
        // full screen on the wrong screen, which must leave to move.
        let leaving = matches.filter { match in
            guard Accessibility.isFullScreen(match.element) else { return false }
            return !match.saved.fullScreen || displayID(of: match.element, among: displays) != target(match)?.id
        }
        leaving.forEach { Accessibility.setFullScreen($0.element, false) }

        var summary = "restore \(pass == 1 ? "" : "check ")of \(setup.windows.count) saved windows: "
            + "\(matches.count) found (\(matches.count - byID) by title), \(groups.count) of \(setup.links.count) groups"
            + (untucked ? ", some out of the strip" : "")
            + (leaving.isEmpty ? "" : ", \(leaving.count) out of full screen")

        // Leaving full screen and coming back from the Dock both animate.
        let pause = max(leaving.isEmpty ? 0 : Self.fullScreenPause, untucked ? 0.6 : 0)
        after(pause) { [weak self] in
            guard let self else { return }
            // Then every window that is not full screen goes to its screen,
            // position and size, including those about to go full screen.
            var moved = 0
            for match in matches where !Accessibility.isFullScreen(match.element) {
                guard let screen = screens[match.saved.displayID] else { continue }
                let place = Self.place(match.saved.frame, on: screen.frame)
                if let now = Accessibility.frame(match.element), Self.same(now, place) { continue }
                Accessibility.setFrame(match.element, place)
                moved += 1
            }
            // Last into full screen, one at a time, as macOS animates each.
            let entering = matches.filter { $0.saved.fullScreen && !Accessibility.isFullScreen($0.element) }
            summary += ", \(moved) moved" + (entering.isEmpty ? "" : ", \(entering.count) into full screen")
            self.enterFullScreen(entering[...]) { [weak self] in
                self?.finishRestore(pass: pass, key: key, windows: Set(newID.values), summary: summary)
            }
        }
    }

    private func enterFullScreen(_ remaining: ArraySlice<Match>, then done: @escaping () -> Void) {
        guard let next = remaining.first else { done(); return }
        Accessibility.setFullScreen(next.element, true)
        after(Self.fullScreenPause) { [weak self] in
            self?.enterFullScreen(remaining.dropFirst(), then: done)
        }
    }

    private func finishRestore(pass: Int, key: String, windows: Set<CGWindowID>, summary: String) {
        isRestoring = false
        restoreFinishedAt = Date()
        engine.resume()
        SetupLog.write(summary)

        // Note where each window ended up, so saving keeps the saved place of
        // any the restore could not move until it is moved by hand.
        let listed = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in listed {
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID, windows.contains(id),
                  let frame = Self.bounds(of: entry)
            else { continue }
            restoredFrames[id] = frame
        }
        logNextSave = true

        // Once more after macOS has finished settling windows of its own.
        if pass == 1 {
            schedule(after: Self.secondPassDelay) { [weak self] in
                guard let self, self.currentKey == key else { return }
                self.restore(pass: 2)
            }
        }
    }

    private func schedule(after seconds: TimeInterval, _ work: @escaping () -> Void) {
        let item = DispatchWorkItem { [weak self] in
            self?.pendingRestore = nil
            work()
        }
        pendingRestore = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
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

/// A short record of screen changes, restores and saves, kept to work out what
/// happened when a layout comes back wrong. Screen names and counts only, no
/// window titles; the last 300 lines are kept.
enum SetupLog {
    private static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Stage Left", isDirectory: true)
        // Test runs of a debug build keep out of the real app's record.
        #if DEBUG
        .appendingPathComponent("setups-debug.log")
        #else
        .appendingPathComponent("setups.log")
        #endif

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.append("\(stamp) \(line)")
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

#if DEBUG
// For SetupTest only.
extension SetupManager {
    /// A save as if the screens had long been steady.
    func debugSaveAsSettled() {
        screensChangedAt = .distantPast
        restoreFinishedAt = .distantPast
        save(force: false)
    }

    /// As if a restore had just finished and left every window where it is now.
    func debugMarkRestored() {
        let listed = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in listed {
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID, let frame = Self.bounds(of: entry)
            else { continue }
            restoredFrames[id] = frame
        }
    }

    /// A window's saved frame, placed on its screen as it is now.
    func debugSavedFrame(of id: CGWindowID) -> CGRect? {
        guard let saved = setups[currentKey]?.windows.first(where: { $0.id == id }) else { return nil }
        let displays = Display.connected
        let keys = Self.screenKeys(displays)
        guard let display = displays.first(where: { keys[$0.id] == saved.displayID }), let screen = display.screen
        else { return nil }
        let origin = Geometry.axRect(fromScreen: screen.frame).origin
        return saved.frame.offsetBy(dx: origin.x, dy: origin.y)
    }

    var debugKey: String { currentKey }
    /// Restoring, or with a restore still to come.
    var debugIsRestoring: Bool { isRestoring || pendingRestore != nil }
    /// Behaves as if the Mac were locked.
    static var debugLocked = false
}
#endif
