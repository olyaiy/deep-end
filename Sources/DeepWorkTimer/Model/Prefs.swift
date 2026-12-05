import AppKit
import SwiftUI

/// Every setting, once: its UserDefaults key (the case name), default, and how
/// agents see it (see AgentTools). Views bind with `@AppStorage(.workMinutes)`.
enum Pref: String, CaseIterable {
    // Exposed to agents, in the order they're listed.
    case workMinutes, shortBreakMinutes, longBreakMinutes, sessionsPerLongBreak, dailyGoalMinutes
    case effectsEnabled, hideDesktopIcons, playSound, showTimeInMenuBar, lockBlocklist, appearance
    case musicEnabled, musicSource, musicOnStart, focusPlaylist, pauseMusicOnBreak
    // App only.
    case focusMode, wallpaperPath, autoUpdate

    enum Kind { case int(ClosedRange<Int>), bool, choice([String]), text }

    /// Longest session the dial can be dragged to.
    static let maxWorkMinutes = 120

    var defaultValue: Any {
        switch self {
        case .workMinutes: 50
        case .shortBreakMinutes: 10
        case .longBreakMinutes: 20
        case .sessionsPerLongBreak: 3
        case .dailyGoalMinutes: 240
        case .effectsEnabled, .musicEnabled, .pauseMusicOnBreak, .playSound, .showTimeInMenuBar, .autoUpdate: true
        case .hideDesktopIcons, .lockBlocklist: false
        case .focusMode: FocusController.doNotDisturb
        case .musicSource: MusicController.Source.spotify.rawValue
        case .musicOnStart: MusicController.OnStart.nothing.rawValue
        case .appearance: Appearance.light.rawValue
        case .focusPlaylist, .wallpaperPath: ""
        }
    }

    /// The name, accepted values and description agents get; nil for app-only settings.
    var agent: (key: String, kind: Kind, about: String)? {
        switch self {
        case .workMinutes: ("focus_minutes", .int(1...Self.maxWorkMinutes), "Default focus session length.")
        case .shortBreakMinutes: ("short_break_minutes", .int(1...60), "Break after a session.")
        case .longBreakMinutes: ("long_break_minutes", .int(1...90), "Longer break every few sessions.")
        case .sessionsPerLongBreak: ("sessions_per_long_break", .int(1...8), "Sessions before a long break.")
        case .dailyGoalMinutes: ("daily_goal_minutes", .int(15...720), "Focus time to aim for each day.")
        case .effectsEnabled: ("focus_and_wallpaper", .bool, "Turn on a Focus mode and change the wallpaper during sessions.")
        case .hideDesktopIcons: ("hide_desktop_icons", .bool, "Hide desktop icons during sessions (restarts Finder).")
        case .playSound: ("play_sound", .bool, "Play a sound when a session or break ends.")
        case .showTimeInMenuBar: ("show_time_in_menu_bar", .bool, "Show the time left next to the menu bar icon.")
        case .lockBlocklist: ("lock_blocklist", .bool, "During a session, sites can be blocked but not unblocked.")
        case .appearance: ("appearance", .choice(Appearance.allCases.map(\.rawValue)), "Light, dark, or follow the system.")
        case .musicEnabled: ("music_enabled", .bool, "Show music controls in the popover.")
        case .musicSource: ("music_source", .choice(MusicController.Source.allCases.map(\.rawValue)), "Control Spotify, or whatever app is playing.")
        case .musicOnStart: ("music_on_start", .choice(MusicController.OnStart.allCases.map(\.rawValue)), "What music does when a session starts.")
        case .focusPlaylist: ("focus_playlist", .text, "Spotify playlist or album link for music_on_start = playlist.")
        case .pauseMusicOnBreak: ("pause_music_on_break", .bool, "Pause music when a session ends.")
        case .focusMode, .wallpaperPath, .autoUpdate: nil
        }
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0.defaultValue) }))
    }

    var int: Int { UserDefaults.standard.integer(forKey: rawValue) }
    var bool: Bool { UserDefaults.standard.bool(forKey: rawValue) }
    var string: String { UserDefaults.standard.string(forKey: rawValue) ?? "" }
    func set(_ value: Any) { UserDefaults.standard.set(value, forKey: rawValue) }

    static var longBreakEvery: Int { max(1, Pref.sessionsPerLongBreak.int) }
    static var dailyGoal: Int { max(15, Pref.dailyGoalMinutes.int) }

    /// The user's chosen wallpaper, or nil to use the generated default.
    static var wallpaperURL: URL? {
        let path = Pref.wallpaperPath.string
        return !path.isEmpty && FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
    }
}

extension AppStorage where Value == Int {
    init(_ pref: Pref) { self.init(wrappedValue: pref.defaultValue as! Int, pref.rawValue) }
}
extension AppStorage where Value == Bool {
    init(_ pref: Pref) { self.init(wrappedValue: pref.defaultValue as! Bool, pref.rawValue) }
}
extension AppStorage where Value == String {
    init(_ pref: Pref) { self.init(wrappedValue: pref.defaultValue as! String, pref.rawValue) }
}

/// Calls `onChange` (on the main thread) when any of `prefs` actually changes value,
/// rather than on every UserDefaults write in the process.
final class PrefObserver: NSObject {
    private let prefs: [Pref]
    private let onChange: @MainActor (Pref) -> Void
    private var last: [Pref: String] = [:]

    init(_ prefs: [Pref], onChange: @escaping @MainActor (Pref) -> Void) {
        self.prefs = prefs
        self.onChange = onChange
        super.init()
        for pref in prefs {
            last[pref] = Self.value(pref)
            UserDefaults.standard.addObserver(self, forKeyPath: pref.rawValue, options: [], context: nil)
        }
    }

    private static func value(_ pref: Pref) -> String { "\(UserDefaults.standard.object(forKey: pref.rawValue) ?? "")" }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [self] in
            guard let pref = keyPath.flatMap(Pref.init(rawValue:)) else { return }
            let value = Self.value(pref)
            guard value != last[pref] else { return }
            last[pref] = value
            MainActor.assumeIsolated { onChange(pref) }
        }
    }
}

/// Light, dark, or follow the system. Applied app-wide, so the popover,
/// settings, toasts and pickers all match.
enum Appearance: String, CaseIterable {
    case system, light, dark

    var title: String { self == .system ? "Auto" : rawValue.capitalized }
    var symbol: String { [.system: "circle.lefthalf.filled", .light: "sun.max.fill", .dark: "moon.fill"][self]! }
    static var current: Appearance { Appearance(rawValue: Pref.appearance.string) ?? .light }

    @MainActor
    static func apply(_ appearance: Appearance = current) {
        NSApp.appearance = appearance == .system ? nil : NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
    }
}
