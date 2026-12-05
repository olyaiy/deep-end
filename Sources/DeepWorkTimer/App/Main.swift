import AppKit

// A plain AppKit app: the menu bar item is an NSStatusItem (see MenuBarController),
// which SwiftUI's App lifecycle would only get in the way of.
@main
enum Main {
    static func main() {
        // The same binary, run as `deepend-mcp`, is the MCP server agents launch.
        if URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent == AgentPaths.bridgeName { MCPBridge.run() }
        MainActor.assumeIsolated {
            Pref.registerDefaults()
            Showcase.runIfRequested()
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signals: [DispatchSourceSignal] = []
    private var timer: TimerModel?
    private var menuBar: MenuBarController?
    /// Opened at login rather than by you.
    private var launchedAtLogin = false

    // Take URL events directly (application(_:open:) isn't reliably called for
    // a menu bar app with no windows).
    func applicationWillFinishLaunching(_ notification: Notification) {
        let launch = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURLEvent(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Only one copy runs a session. A second one (opened twice, or by a link
        // while the app restarts) leaves without touching anything: exit() skips
        // the cleanup that would end the other copy's session.
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) { exit(0) }
        MainActor.assumeIsolated {
            Appearance.apply()
            let timer = TimerModel()
            let menuBar = MenuBarController(timer: timer)
            // Pop the window open when a phase ends, without stealing the keyboard.
            timer.onPhaseEnded = { [weak menuBar] in menuBar?.show(focus: false) }
            (self.timer, self.menuBar) = (timer, menuBar)
            FocusController.shared.refresh()
            // Carry on a session from before an update (or a crash); otherwise clean
            // up anything left on. This runs once macOS has reported the displays.
            timer.restoreSession() ? SessionEffects.resume() : SessionEffects.revert()
            SessionEffects.watchSettings()
            AgentPaths.refreshCommandLink()
            AgentControlServer.start()
            Updater.shared.start()
            // Starts listening for Spotify's playback changes.
            MusicController.shared.refresh()
            Task.detached(priority: .background) { _ = DefaultWallpaper.url() }

            // Opening the app yourself shows its window, so it's clear where it went: not at
            // login, not when restarted for an update, a deepwork:// link or an agent.
            let isDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
            let args = CommandLine.arguments
            if isDefault, !launchedAtLogin, !args.contains(Relaunch.argument), !args.contains("--from-agent") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak menuBar] in menuBar?.show() }
            }
        }

        // A display that was unplugged mid-session gets its wallpaper back when it returns.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if TimerModel.live?.phase != .work { FocusAndWallpaper.restoreWallpapers() } }
        }
        // `kill` (SIGTERM) skips applicationWillTerminate, so clean up anyway.
        // SIGUSR1 is build.sh asking to swap in a new build (see Relaunch).
        onSignal(SIGTERM) { Self.endSession(); exit(0) }
        onSignal(SIGUSR1) { Relaunch.now() }
    }

    private func onSignal(_ number: Int32, _ handler: @escaping @MainActor () -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated(handler) }
        source.resume()
        signals.append(source)
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: string) else { return }
        MainActor.assumeIsolated { URLCommands.handle(url) }
    }

    /// Opening the app again while it runs (Spotlight, Finder, the Dock) shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { MenuBarController.shared?.show() }
        return false
    }

    /// Quitting ends a session (an update hands it over instead; see Relaunch).
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.endSession() }
    }

    @MainActor
    private static func endSession() {
        TimerModel.live?.stop()
        TimerModel.live?.persist()
        SessionEffects.revert()
    }
}

/// `deepwork://` commands, for Shortcuts, Raycast, Alfred, or `open` in a terminal:
///   deepwork://start?minutes=50&intent=Write%20docs   deepwork://toggle
///   deepwork://pause   deepwork://resume   deepwork://stop   deepwork://skip
///   deepwork://add?minutes=5   deepwork://subtract?minutes=5   deepwork://open
@MainActor
enum URLCommands {
    static func handle(_ url: URL) {
        guard url.scheme == "deepwork", let timer = TimerModel.live else { return }
        let command = (url.host ?? url.path).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let minutes = query.first { $0.name == "minutes" }?.value.flatMap(Int.init)
        switch command {
        case "start": try? timer.start(minutes: minutes, title: query.first { $0.name == "intent" }?.value)
        case "toggle": timer.phase == .idle ? timer.startWork() : timer.togglePause()
        case "pause": timer.pause()
        case "resume": timer.resume()
        case "stop": timer.stop()
        case "skip": timer.skip()
        case "add": try? timer.addTime(minutes ?? (timer.canContinueSession ? 10 : 5))
        case "subtract": timer.adjust(minutes: -(minutes ?? 5))
        case "open": MenuBarController.shared?.show()
        case "relaunch": Relaunch.now()
        default: break
        }
    }
}

/// Restarts the app into whatever build is installed, without interrupting a
/// session. build.sh swaps the new bundle in, then sends SIGUSR1 (or open
/// deepwork://relaunch by hand): this saves the timer, quits without undoing
/// anything (sites stay blocked, Focus stays on), and reopens the app, which
/// picks the session back up from the saved end date (TimerModel.restoreSession).
@MainActor
enum Relaunch {
    /// Tells the reopened app it was restarted, not opened by you.
    static let argument = "--relaunched"

    static func now() {
        TimerModel.live?.persist()
        UserDefaults.standard.synchronize()
        // A detached helper waits for this process to exit, then opens the app again.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$0\" --args \(argument)",
                             Bundle.main.bundlePath]
        try? process.run()
        // exit() skips applicationWillTerminate, so the session isn't ended.
        exit(0)
    }
}
