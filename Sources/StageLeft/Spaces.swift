import AppKit

/// Which desktop — macOS calls them Spaces — each screen is showing, and which
/// Spaces a window is on.
///
/// macOS has no public way to ask, so this uses the window server's private
/// interface, as window managers such as yabai do. It is looked up by name when
/// first needed: if a macOS update removes or changes it, every answer here is
/// nil, and Stage Left treats each screen as a single stage, as it did before.
enum Spaces {
    typealias SpaceID = UInt64

    /// One reading of every screen's Spaces.
    struct Layout {
        /// The Space each screen is showing, by display ID.
        let current: [String: SpaceID]
        /// Every Space that exists, on any screen.
        let all: Set<SpaceID>
        /// Spaces given over to a full-screen app.
        let fullScreen: Set<SpaceID>
        /// Each screen's Spaces in order, by display ID.
        let ordered: [String: [SpaceID]]
    }

    static var isAvailable: Bool { API.shared != nil }

    /// One round trip to the window server.
    static func layout(of displays: [Display]) -> Layout? {
        guard let api = API.shared,
              let entries = api.copyManagedDisplaySpaces(api.connection)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }

        var current: [String: SpaceID] = [:]
        var ordered: [String: [SpaceID]] = [:]
        var all = Set<SpaceID>()
        var fullScreen = Set<SpaceID>()

        for entry in entries {
            var spaces: [SpaceID] = []
            for space in entry["Spaces"] as? [[String: Any]] ?? [] {
                guard let id = (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else { continue }
                spaces.append(id)
                all.insert(id)
                // Type 4 is a full-screen app's Space; 0 is an ordinary desktop.
                if (space["type"] as? NSNumber)?.intValue == 4 { fullScreen.insert(id) }
            }
            let shown = ((entry["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber)?.uint64Value

            // With "Displays have separate Spaces" switched off, a single entry
            // named Main covers every screen. Otherwise the entry is named by
            // the screen's UUID, the same one Display uses as its ID.
            let name = entry["Display Identifier"] as? String ?? ""
            let screens = name == "Main"
                ? displays
                : displays.filter { $0.id.caseInsensitiveCompare(name) == .orderedSame }
            for display in screens {
                ordered[display.id] = spaces
                if let shown { current[display.id] = shown }
            }
        }
        return Layout(current: current, all: all, fullScreen: fullScreen, ordered: ordered)
    }

    /// The Spaces a window is on: one as a rule, several for a window shown on
    /// every desktop, none for a minimised window or a hidden app's. One round
    /// trip per call.
    static func spaces(of window: CGWindowID) -> Set<SpaceID>? {
        guard let api = API.shared,
              let found = api.copySpacesForWindows(api.connection, allSpaces, [window] as CFArray)?
                .takeRetainedValue() as? [NSNumber]
        else { return nil }
        return Set(found.map(\.uint64Value))
    }

    /// The selector for every kind of Space: current, other and user.
    private static let allSpaces: Int32 = 0x7

    private struct API {
        typealias MainConnection = @convention(c) () -> Int32
        typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
        typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

        let connection: Int32
        let copyManagedDisplaySpaces: CopyManagedDisplaySpaces
        let copySpacesForWindows: CopySpacesForWindows

        static let shared: API? = {
            guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
                  let main = dlsym(handle, "SLSMainConnectionID"),
                  let displays = dlsym(handle, "SLSCopyManagedDisplaySpaces"),
                  let windows = dlsym(handle, "SLSCopySpacesForWindows")
            else { return nil }
            return API(connection: unsafeBitCast(main, to: MainConnection.self)(),
                       copyManagedDisplaySpaces: unsafeBitCast(displays, to: CopyManagedDisplaySpaces.self),
                       copySpacesForWindows: unsafeBitCast(windows, to: CopySpacesForWindows.self))
        }()
    }
}
