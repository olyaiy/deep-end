import AppKit
import Observation

/// Everything a focus session switches on, and puts back afterwards: blocked
/// sites, music, hidden desktop icons, the Focus mode and the wallpaper.
/// Each part remembers in UserDefaults that it's on, so a crash or a kill
/// mid-session is cleaned up on the next launch.
@MainActor
enum SessionEffects {
    /// `continuing`: a session that just ended is carrying on ("+10").
    static func apply(continuing: Bool = false) {
        SiteBlocker.shared.apply()
        MusicController.shared.sessionStarted(continuing: continuing)
        if Pref.hideDesktopIcons.bool { DesktopIcons.hide() }
        if Pref.effectsEnabled.bool { FocusAndWallpaper.apply() }
    }

    /// After the app restarts mid-session (an update, or a crash). The Focus and
    /// wallpaper are still in place; blocking is re-applied in case the site list changed.
    static func resume() {
        SiteBlocker.shared.apply()
        if Pref.hideDesktopIcons.bool { DesktopIcons.hide() }
    }

    static func revert() {
        SiteBlocker.shared.clear()
        MusicController.shared.sessionEnded()
        DesktopIcons.restore()
        FocusAndWallpaper.revert()
    }

    private static var observer: PrefObserver?

    /// Settings changed while a session runs take effect straight away, rather
    /// than at the next one. (Blocked sites already do; see SiteBlocker.)
    static func watchSettings() {
        observer = PrefObserver([.effectsEnabled, .hideDesktopIcons, .focusMode, .wallpaperPath, .shortBreakMinutes, .longBreakMinutes]) { pref in
            guard let timer = TimerModel.live else { return }
            switch (pref, timer.phase) {
            case (.effectsEnabled, .work): Pref.effectsEnabled.bool ? FocusAndWallpaper.apply() : FocusAndWallpaper.revert()
            // The helper replaces the Focus it turned on with the new one.
            case (.focusMode, .work) where FocusAndWallpaper.isActive: FocusController.shared.turnOn()
            case (.wallpaperPath, .work) where FocusAndWallpaper.isActive: FocusAndWallpaper.showSessionWallpaper()
            case (.hideDesktopIcons, .work): Pref.hideDesktopIcons.bool ? DesktopIcons.hide() : DesktopIcons.restore()
            case (.shortBreakMinutes, .shortBreak): timer.setPhaseLength(minutes: Pref.shortBreakMinutes.int)
            case (.longBreakMinutes, .longBreak): timer.setPhaseLength(minutes: Pref.longBreakMinutes.int)
            default: break
            }
        }
    }
}

/// The Focus mode and the session wallpaper.
///
/// The rule: a screen's wallpaper is only swapped once its original is saved,
/// and a saved original is only discarded once it's actually been put back.
/// Originals are persisted, so a crash, a kill, or a display that's unplugged
/// mid-session gets restored later (on next launch or when it reconnects).
@MainActor
enum FocusAndWallpaper {
    private static let activeKey = "effects.active", savedKey = "effects.savedWallpapers"
    private static var defaults: UserDefaults { .standard }
    static var isActive: Bool { defaults.bool(forKey: activeKey) }

    /// Originals restored this run. macOS can keep reporting the old wallpaper for
    /// a moment after a change, so this beats re-reading it if a new session starts soon after.
    private static var lastRestored: [String: String] = [:]

    private static var saved: [String: String] {
        get { defaults.dictionary(forKey: savedKey) as? [String: String] ?? [:] }
        set { newValue.isEmpty ? defaults.removeObject(forKey: savedKey) : defaults.set(newValue, forKey: savedKey) }
    }

    static func apply() {
        guard !isActive else { return }
        defaults.set(true, forKey: activeKey)
        showSessionWallpaper()
        FocusController.shared.turnOn()
    }

    static func revert() {
        let wasActive = isActive
        restoreWallpapers()
        defaults.set(false, forKey: activeKey)
        if wasActive { FocusController.shared.turnOff() }
    }

    static func showSessionWallpaper() {
        guard let wallpaper = Pref.wallpaperURL ?? DefaultWallpaper.url() else { return }
        var originals = saved
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            if originals[id] == nil { originals[id] = originalWallpaper(for: screen, id: id) }
            // Without a known original we couldn't put it back, so leave it alone.
            guard originals[id] != nil else { continue }
            // Save before changing anything, so a crash right here is still recoverable.
            saved = originals
            setWallpaper(wallpaper, for: screen)
        }
    }

    /// Put back any saved originals for the screens connected right now.
    /// Ones for disconnected screens stay saved until they reconnect.
    static func restoreWallpapers() {
        var remaining = saved
        guard !remaining.isEmpty else { return }
        for screen in NSScreen.screens {
            guard let id = screen.displayID, let path = remaining[id], setWallpaper(URL(fileURLWithPath: path), for: screen) else { continue }
            remaining[id] = nil
            lastRestored[id] = path
        }
        saved = remaining
    }

    /// The screen's current wallpaper, as long as it's a real image file and not
    /// one of ours (e.g. left over from an interrupted session).
    private static func originalWallpaper(for screen: NSScreen, id: String) -> String? {
        let ours = [Pref.wallpaperURL, DefaultWallpaper.url()].compactMap { $0?.standardizedFileURL.path }
        if let current = NSWorkspace.shared.desktopImageURL(for: screen), current.isFileURL,
           FileManager.default.fileExists(atPath: current.path), !ours.contains(current.standardizedFileURL.path) {
            return current.path
        }
        return lastRestored[id]
    }

    @discardableResult
    private static func setWallpaper(_ url: URL, for screen: NSScreen) -> Bool {
        do {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [
                .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true,
            ])
            return true
        } catch {
            NSLog("Deep End: couldn't set wallpaper on %@: %@", screen.localizedName, String(describing: error))
            return false
        }
    }
}

extension NSScreen {
    var displayID: String? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue }
}

/// A calm dark wallpaper generated on first use, so effects work before you pick your own.
enum DefaultWallpaper {
    static func url() -> URL? {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("DeepWorkTimer", isDirectory: true)
        let url = dir.appendingPathComponent("deep-work-wallpaper.png")
        if fm.fileExists(atPath: url.path) { return url }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let width = 3840, height = 2160
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.12, blue: 0.20, alpha: 1),
                   ending: NSColor(srgbRed: 0.03, green: 0.04, blue: 0.07, alpha: 1))?
            .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)
        let text = NSAttributedString(string: "deep work", attributes: [
            .font: NSFont.systemFont(ofSize: 96, weight: .ultraLight), .foregroundColor: NSColor(white: 1, alpha: 0.14), .kern: 24,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil else { return nil }
        return url
    }
}

/// Hides the desktop icons for a session the same way as
/// `defaults write com.apple.finder CreateDesktop false`: Finder reads that when
/// it starts, so it's restarted (its open windows come back). Icons you'd hidden
/// yourself stay hidden; only ones a session hid are shown again, even after a crash.
enum DesktopIcons {
    private static let hidKey = "effects.hidDesktopIcons"

    static func hide() {
        let defaults = UserDefaults.standard, finder = UserDefaults(suiteName: "com.apple.finder")
        guard !defaults.bool(forKey: hidKey) else { return }
        if finder?.object(forKey: "CreateDesktop") != nil, finder?.bool(forKey: "CreateDesktop") == false { return }
        // Remembered first, so a crash right after still gets them shown again.
        defaults.set(true, forKey: hidKey)
        setShown(false)
    }

    static func restore() {
        guard UserDefaults.standard.bool(forKey: hidKey) else { return }
        UserDefaults.standard.removeObject(forKey: hidKey)
        setShown(true)
    }

    private static func setShown(_ shown: Bool) {
        Task {
            _ = try? await Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", shown ? "true" : "false"])
            _ = try? await Shell.run("/usr/bin/killall", ["Finder"])
        }
    }
}

/// Turns a macOS Focus mode on for work sessions, through the Deep Work Focus
/// helper (Sources/DeepWorkFocus). The helper edits the Focus database, which
/// needs Full Disk Access; it runs from a LaunchAgent so that grant is its own,
/// not this app's (which a rebuild would reset). Requests go through files: we
/// write focus-request.json, launchd runs the helper, it answers in focus-status.json.
@MainActor @Observable
final class FocusController {
    static let shared = FocusController()

    enum State: Equatable {
        case checking
        /// The helper app isn't installed (build.sh puts it in ~/Applications).
        case missingHelper
        /// Installed, but it hasn't been given Full Disk Access yet.
        case needsAccess
        case ready
        case failed(String)
    }

    struct Mode: Identifiable, Hashable { let id: String, name: String }

    private(set) var state = State.checking
    private(set) var modes = [Mode(id: FocusController.doNotDisturb, name: "Do Not Disturb")]

    nonisolated static let doNotDisturb = "com.apple.donotdisturb.mode.default"
    static let helperURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Deep Work Focus.app")
    private static let agentLabel = "com.olyaiy.DeepWorkTimer.focus"
    private let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/DeepWorkTimer", isDirectory: true)
    private var requestURL: URL { support.appendingPathComponent("focus-request.json") }
    private var statusURL: URL { support.appendingPathComponent("focus-status.json") }
    private var agentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(Self.agentLabel).plist")
    }

    func turnOn() {
        guard Pref.effectsEnabled.bool else { return }
        Task { await send(["action": "on", "mode": Pref.focusMode.string]) }
    }

    /// Only ends the Focus the timer turned on, never one you set yourself.
    func turnOff() { Task { await send(["action": "off"]) } }

    /// Installs the LaunchAgent if needed and asks the helper how things stand.
    func refresh() {
        Task {
            guard FileManager.default.fileExists(atPath: Self.helperURL.path) else { return state = .missingHelper }
            await installAgentIfNeeded()
            await send(["action": "status"])
        }
    }

    /// Opens Privacy & Security › Full Disk Access and shows the helper in Finder to drag in.
    func openFullDiskAccessSettings() {
        NSWorkspace.shared.activateFileViewerSelecting([Self.helperURL])
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func installAgentIfNeeded() async {
        let plist: [String: Any] = [
            "Label": Self.agentLabel,
            "ProgramArguments": [Self.helperURL.appendingPathComponent("Contents/MacOS/DeepWorkFocus").path],
            "WatchPaths": [requestURL.path], "ThrottleInterval": 1, "ProcessType": "Interactive",
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return }
        let fm = FileManager.default, domain = "gui/\(getuid())"
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: requestURL.path) { fm.createFile(atPath: requestURL.path, contents: Data("{}".utf8)) }
        let loaded = (try? await Shell.run("/bin/launchctl", ["print", "\(domain)/\(Self.agentLabel)"])) != nil
        if loaded, (try? Data(contentsOf: agentURL)) == data { return }
        try? fm.createDirectory(at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: agentURL)
        if loaded { _ = try? await Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(Self.agentLabel)"]) }
        _ = try? await Shell.run("/bin/launchctl", ["bootstrap", domain, agentURL.path])
    }

    /// Writes a request and waits (briefly) for the helper's answer.
    private func send(_ request: [String: String]) async {
        guard FileManager.default.fileExists(atPath: Self.helperURL.path) else { return state = .missingHelper }
        let id = UUID().uuidString
        guard let data = try? JSONSerialization.data(withJSONObject: request.merging(["id": id]) { $1 }) else { return }
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? data.write(to: requestURL, options: .atomic)
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(150))
            guard let raw = try? Data(contentsOf: statusURL),
                  let reply = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any], reply["id"] as? String == id else { continue }
            if reply["ok"] as? Bool == true {
                state = .ready
                let list = (reply["modes"] as? [[String: String]] ?? []).compactMap { item in
                    item["id"].flatMap { id in item["name"].map { Mode(id: id, name: $0) } }
                }
                if !list.isEmpty { modes = list }
            } else {
                state = reply["error"] as? String == "no-access" ? .needsAccess : .failed(reply["message"] as? String ?? "Something went wrong.")
            }
            return
        }
        state = .failed("The Focus helper didn't respond.")
    }
}
