import AppKit

/// UserDefaults keys and registered defaults. Views bind to the same keys with @AppStorage.
enum Prefs {
    enum Key {
        static let workMinutes = "workMinutes"
        static let shortBreakMinutes = "shortBreakMinutes"
        static let longBreakMinutes = "longBreakMinutes"
        static let sessionsPerLongBreak = "sessionsPerLongBreak"
        static let dailyGoalMinutes = "dailyGoalMinutes"
        static let effectsEnabled = "effectsEnabled"
        static let hideDesktopIcons = "hideDesktopIcons"
        static let focusMode = "focusMode"
        static let musicEnabled = "musicEnabled"
        static let musicSource = "musicSource"
        static let musicOnStart = "musicOnStart"
        static let focusPlaylist = "focusPlaylist"
        static let pauseMusicOnBreak = "pauseMusicOnBreak"
        static let wallpaperPath = "wallpaperPath"
        static let playSound = "playSound"
        static let showTimeInMenuBar = "showTimeInMenuBar"
        static let appearance = "appearance"
        /// During a session, sites can be added to the blocklist but not removed.
        static let lockBlocklist = "lockBlocklist"
        /// Download and install new releases from GitHub on their own (see Updater).
        static let autoUpdate = "autoUpdate"
    }

    /// Longest session the dial can be dragged to.
    static let maxWorkMinutes = 120

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.workMinutes: 50,
            Key.shortBreakMinutes: 10,
            Key.longBreakMinutes: 20,
            Key.sessionsPerLongBreak: 3,
            Key.dailyGoalMinutes: 240,
            Key.effectsEnabled: true,
            Key.hideDesktopIcons: false,
            Key.focusMode: "com.apple.donotdisturb.mode.default",
            Key.musicEnabled: true,
            Key.musicSource: "spotify",
            Key.musicOnStart: "nothing",
            Key.focusPlaylist: "",
            Key.pauseMusicOnBreak: true,
            Key.wallpaperPath: "",
            Key.playSound: true,
            Key.showTimeInMenuBar: true,
            Key.appearance: Appearance.light.rawValue,
            Key.lockBlocklist: false,
            Key.autoUpdate: true,
        ])
    }

    private static var d: UserDefaults { .standard }

    static var workMinutes: Int { d.integer(forKey: Key.workMinutes) }
    static var shortBreakMinutes: Int { d.integer(forKey: Key.shortBreakMinutes) }
    static var longBreakMinutes: Int { d.integer(forKey: Key.longBreakMinutes) }
    static var sessionsPerLongBreak: Int { max(1, d.integer(forKey: Key.sessionsPerLongBreak)) }
    static var dailyGoalMinutes: Int { max(15, d.integer(forKey: Key.dailyGoalMinutes)) }
    static var effectsEnabled: Bool { d.bool(forKey: Key.effectsEnabled) }
    static var hideDesktopIcons: Bool { d.bool(forKey: Key.hideDesktopIcons) }
    static var musicEnabled: Bool { d.bool(forKey: Key.musicEnabled) }
    @MainActor static var musicSource: MusicController.Source { .init(rawValue: d.string(forKey: Key.musicSource) ?? "") ?? .spotify }
    @MainActor static var musicOnStart: MusicController.OnStart { .init(rawValue: d.string(forKey: Key.musicOnStart) ?? "") ?? .nothing }
    @MainActor static var focusPlaylistURI: String? { MusicController.spotifyURI(from: d.string(forKey: Key.focusPlaylist) ?? "") }
    static var pauseMusicOnBreak: Bool { d.bool(forKey: Key.pauseMusicOnBreak) }
    static var autoUpdate: Bool { d.bool(forKey: Key.autoUpdate) }

    /// Identifier of the Focus mode to turn on, e.g. com.apple.focus.work.
    static var focusMode: String { d.string(forKey: Key.focusMode) ?? "com.apple.donotdisturb.mode.default" }
    static var playSound: Bool { d.bool(forKey: Key.playSound) }

    /// The user's chosen wallpaper, or nil to use the generated default.
    static var wallpaperURL: URL? {
        let path = d.string(forKey: Key.wallpaperPath) ?? ""
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// Light, dark, or follow the system. Applied app-wide, so the popover,
/// settings, toasts and pickers all match.
enum Appearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }

    static var current: Appearance {
        Appearance(rawValue: UserDefaults.standard.string(forKey: Prefs.Key.appearance) ?? "") ?? .light
    }

    @MainActor
    static func apply(_ appearance: Appearance = current) {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
