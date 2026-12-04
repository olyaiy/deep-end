import AppKit
import Darwin

// Lets AI agents (Claude Code, the Claude app, Codex, any MCP client) run Deep End.
//
//   agent ──stdio MCP──▶ deepend-mcp (inside the app bundle) ──Unix socket──▶ this file
//
// The bridge handles the MCP handshake and forwards `tools/list` and `tools/call`
// here as JSON-RPC lines, so the tool list and every handler live in one place.
// The socket sits in the user's Application Support folder with 0600 permissions
// and only answers processes running as the same user. Nothing listens on the network.

enum AgentPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Deep End", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var socket: URL { support.appendingPathComponent("control.sock") }
    /// A stable path agents are configured with. It points at the bridge inside
    /// whichever copy of the app ran last, so configs survive the app moving.
    static var command: URL { support.appendingPathComponent("deepend-mcp") }
    static var bundledBridge: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/deepend-mcp") }

    static func refreshCommandLink() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundledBridge.path) else { return }
        if (try? fm.destinationOfSymbolicLink(atPath: command.path)) == bundledBridge.path { return }
        try? fm.removeItem(at: command)
        try? fm.createSymbolicLink(at: command, withDestinationURL: bundledBridge)
    }
}

// MARK: Socket server

final class AgentControlServer {
    static let shared = AgentControlServer()
    private var listener: Int32 = -1

    func start() {
        let path = AgentPaths.socket.path
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(path.utf8)
        guard bytes.count < capacity else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); return }
        chmod(path, 0o600)
        listener = fd
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "Deep End agent control"
        thread.start()
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { if errno == EINTR { continue } else { return } }
            // Only the same user may drive the app.
            var uid = uid_t(), gid = gid_t()
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            Thread { Self.serve(client) }.start()
        }
    }

    private static func serve(_ fd: Int32) {
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                guard !line.isEmpty else { continue }
                let reply = DispatchQueue.main.sync { MainActor.assumeIsolated { AgentTools.handle(line) } }
                guard var data = reply else { continue }
                data.append(0x0A)
                do { try handle.write(contentsOf: data) } catch { return }
            }
        }
    }
}

// MARK: Tools

struct ToolError: Error { let message: String; init(_ m: String) { message = m } }

@MainActor
enum AgentTools {
    typealias JSON = [String: Any]

    /// One JSON-RPC request in, one response out (nil for notifications).
    static func handle(_ line: Data) -> Data? {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? JSON else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = request["id"] else { return nil }
        let method = request["method"] as? String ?? ""
        let params = request["params"] as? JSON ?? [:]
        switch method {
        case "tools/list":
            return encode(["jsonrpc": "2.0", "id": id, "result": ["tools": definitions]])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? JSON ?? [:]
            return encode(["jsonrpc": "2.0", "id": id, "result": call(name, args)])
        default:
            return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]])
        }
    }

    private static func encode(_ object: JSON) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func call(_ name: String, _ args: JSON) -> JSON {
        do {
            guard let tool = tools.first(where: { $0.name == name }) else { throw ToolError("Unknown tool \(name).") }
            let result = try tool.run(args)
            let text = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return ["content": [["type": "text", "text": text]], "structuredContent": result, "isError": false]
        } catch let error as ToolError {
            return ["content": [["type": "text", "text": error.message]], "isError": true]
        } catch {
            return ["content": [["type": "text", "text": "\(error)"]], "isError": true]
        }
    }

    struct Tool {
        let name: String
        let title: String
        let description: String
        var properties: JSON = [:]
        var required: [String] = []
        var readOnly = false
        var destructive = false
        var idempotent = false
        let run: (JSON) throws -> JSON

        var definition: JSON {
            [
                "name": name,
                "title": title,
                "description": description,
                "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as JSON,
                "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": destructive,
                                "idempotentHint": idempotent, "openWorldHint": false] as JSON,
            ]
        }
    }

    static var definitions: [JSON] { tools.map(\.definition) }

    // Schema helpers
    private static func int(_ description: String, min: Int, max: Int) -> JSON {
        ["type": "integer", "minimum": min, "maximum": max, "description": description]
    }
    private static func string(_ description: String) -> JSON { ["type": "string", "description": description] }
    private static func bool(_ description: String) -> JSON { ["type": "boolean", "description": description] }
    private static func sites(_ description: String) -> JSON {
        ["type": "array", "items": ["type": "string"], "minItems": 1, "description": description]
    }

    private static var timer: TimerModel {
        get throws {
            guard let timer = TimerModel.live else { throw ToolError("Deep End is still starting. Try again in a moment.") }
            return timer
        }
    }
    private static var blocker: SiteBlocker { SiteBlocker.shared }

    static let tools: [Tool] = [
        // Reading
        Tool(name: "get_status", title: "Get status",
             description: "What Deep End is doing right now: the phase (idle, focus, short_break, long_break), time left and when it ends, the session's title, today's progress against the daily goal, what's blocked and the music. Call this first.",
             readOnly: true, idempotent: true) { _ in try status() },
        Tool(name: "get_history", title: "Get focus history",
             description: "Focus time per day, newest first, with each session's title, length and whether it ran to the end.",
             properties: ["days": int("How many days back, including today. Default 7.", min: 1, max: 365)],
             readOnly: true, idempotent: true) { args in try history(days: args["days"] as? Int ?? 7) },

        // Timer
        Tool(name: "start_session", title: "Start a focus session",
             description: "Start focusing. Blocks the chosen sites and turns on Focus mode and the wallpaper if those are enabled. Ends a running break first; resumes a paused session instead of starting a new one. Fails if a session is already running.",
             properties: ["minutes": int("Length in minutes. Defaults to the user's focus length.", min: 1, max: Prefs.maxWorkMinutes),
                          "title": string("What the session is for, e.g. \"Write the Q4 plan\". Keeps the last title if omitted.")]) { args in
            let timer = try timer
            if let title = args["title"] as? String { timer.intention = title.trimmingCharacters(in: .whitespacesAndNewlines) }
            switch timer.phase {
            case .work:
                guard timer.isPaused else { throw ToolError("A focus session is already running. Use add_time, set_time_remaining or end_session.") }
                timer.resume()
            case .shortBreak, .longBreak:
                timer.stop()
                timer.startWork(minutes: args["minutes"] as? Int)
            case .idle:
                timer.startWork(minutes: args["minutes"] as? Int)
            }
            return try status()
        },
        Tool(name: "pause", title: "Pause", description: "Pause the running focus session or break.", idempotent: true) { _ in
            let timer = try timer
            guard timer.phase != .idle else { throw ToolError("Nothing is running.") }
            timer.pause()
            return try status()
        },
        Tool(name: "resume", title: "Resume", description: "Resume a paused focus session or break.", idempotent: true) { _ in
            let timer = try timer
            guard timer.phase != .idle else { throw ToolError("Nothing is running.") }
            timer.resume()
            return try status()
        },
        Tool(name: "end_session", title: "End the session",
             description: "Stop the current focus session or break now. Focus time so far is logged as an early finish; blocking, Focus mode and the wallpaper are switched back.",
             destructive: true) { _ in
            let timer = try timer
            guard timer.phase != .idle else { throw ToolError("Nothing is running.") }
            let logged = timer.phase == .work ? max(0, timer.phaseDuration - timer.remaining) : 0
            timer.stop()
            var result = try status()
            result["logged_minutes"] = Int(logged / 60)
            return result
        },
        Tool(name: "skip_to_break", title: "Skip to the break",
             description: "End the focus session early (logged as an early finish) and start its break straight away.") { _ in
            let timer = try timer
            guard timer.phase == .work else { throw ToolError("Only a focus session can be skipped to its break.") }
            timer.skip()
            return try status()
        },
        Tool(name: "add_time", title: "Add or remove time",
             description: "Lengthen (positive) or shorten (negative) what's running. Right after a session finishes, a positive amount carries it on as one longer session.",
             properties: ["minutes": int("Minutes to add; negative to take away.", min: -Prefs.maxWorkMinutes, max: Prefs.maxWorkMinutes)],
             required: ["minutes"]) { args in
            let timer = try timer
            let minutes = args["minutes"] as? Int ?? 0
            if timer.canContinueSession && minutes > 0 {
                timer.continueSession(minutes: minutes)
            } else {
                guard timer.phase != .idle else { throw ToolError("Nothing is running.") }
                timer.adjust(minutes: minutes)
            }
            return try status()
        },
        Tool(name: "set_time_remaining", title: "Set time left",
             description: "Set exactly how long is left in the running session or break.",
             properties: ["minutes": int("Minutes left.", min: 1, max: Prefs.maxWorkMinutes)], required: ["minutes"], idempotent: true) { args in
            let timer = try timer
            guard timer.phase != .idle else { throw ToolError("Nothing is running.") }
            timer.setRemaining(TimeInterval((args["minutes"] as? Int ?? 1) * 60))
            return try status()
        },
        Tool(name: "rename_session", title: "Rename the session",
             description: "Change what the current (or next) session is called. It's saved with the session in history.",
             properties: ["title": string("The new title.")], required: ["title"], idempotent: true) { args in
            let timer = try timer
            timer.intention = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return try status()
        },
        Tool(name: "start_break", title: "Start the break",
             description: "Start the break that's waiting after a finished session.") { _ in
            let timer = try timer
            guard timer.phase == .idle, timer.pendingBreak != nil else { throw ToolError("No break is waiting. A break is offered when a session finishes.") }
            timer.startBreak()
            return try status()
        },
        Tool(name: "skip_break", title: "Skip the break",
             description: "Skip the waiting break, or end the break that's running, and get ready for the next session.") { _ in
            let timer = try timer
            if timer.phase.isBreak { timer.stop() }
            else if timer.pendingBreak != nil { timer.skipBreak() }
            else { throw ToolError("There's no break to skip.") }
            return try status()
        },

        // Blocking
        Tool(name: "get_blocklist", title: "Get the blocklist",
             description: "Every category (built-in and the user's own) with its sites and whether each is blocked, plus the user's own sites. Sites are only blocked during focus sessions.",
             readOnly: true, idempotent: true) { _ in blocklist() },
        Tool(name: "set_blocking", title: "Turn blocking on or off",
             description: "Turn website blocking during focus sessions on or off entirely.",
             properties: ["enabled": bool("true to block during sessions.")], required: ["enabled"], idempotent: true) { args in
            let enabled = args["enabled"] as? Bool ?? true
            if !enabled { try checkUnlocked() }
            blocker.settings.enabled = enabled
            return blocklist()
        },
        Tool(name: "set_category", title: "Block or unblock a category",
             description: "Block or unblock a whole category, e.g. Social, Video, News, Shopping, Games, Sports, Chat, Mail, or one of the user's own.",
             properties: ["category": string("Category name or id."), "blocked": bool("true to block it.")],
             required: ["category", "blocked"], idempotent: true) { args in
            let category = try findCategory(args["category"] as? String)
            let blocked = args["blocked"] as? Bool ?? true
            if !blocked { try checkUnlocked() }
            if blocker.isOn(category) != blocked { blocker.toggle(category) }
            return blocklist()
        },
        Tool(name: "block_sites", title: "Block sites",
             description: "Block one or more websites during focus sessions. Accepts domains or URLs (\"reddit.com\", \"https://www.youtube.com/watch\"). A site that was allowed inside a blocked category is blocked again; anything else is added to the user's own sites.",
             properties: ["sites": sites("Domains or URLs.")], required: ["sites"], idempotent: true) { args in
            var added: [String] = [], invalid: [String] = []
            for raw in args["sites"] as? [String] ?? [] {
                guard let domain = SiteBlocker.normalize(raw) else { invalid.append(raw); continue }
                if blocker.settings.excludedDomains.contains(domain),
                   blocker.allCategories.contains(where: { blocker.isOn($0) && $0.domains.contains(domain) }) {
                    blocker.settings.excludedDomains.remove(domain)
                } else {
                    blocker.add(site: domain)
                }
                added.append(domain)
            }
            var result = blocklist()
            result["blocked"] = added
            if !invalid.isEmpty { result["not_websites"] = invalid }
            return result
        },
        Tool(name: "unblock_sites", title: "Unblock sites",
             description: "Stop blocking one or more websites. The user's own sites are removed; a site inside a built-in category is marked allowed so the rest of the category stays blocked.",
             properties: ["sites": sites("Domains or URLs.")], required: ["sites"], destructive: true, idempotent: true) { args in
            try checkUnlocked()
            var unblocked: [String] = [], notFound: [String] = []
            for raw in args["sites"] as? [String] ?? [] {
                guard let domain = SiteBlocker.normalize(raw) else { notFound.append(raw); continue }
                var found = false
                if blocker.settings.customSites.contains(domain) { blocker.remove(site: domain); found = true }
                for category in blocker.settings.customCategories where category.domains.contains(domain) {
                    blocker.remove(site: domain, from: category.id); found = true
                }
                if BlockCategory.builtIn.contains(where: { $0.domains.contains(domain) }) {
                    blocker.settings.excludedDomains.insert(domain); found = true
                }
                (found ? { unblocked.append(domain) } : { notFound.append(raw) })()
            }
            var result = blocklist()
            result["unblocked"] = unblocked
            if !notFound.isEmpty { result["not_on_the_list"] = notFound }
            return result
        },
        Tool(name: "create_category", title: "Create a category",
             description: "Make a new category of sites the user can block as a group. It starts blocked.",
             properties: ["name": string("Category name, e.g. \"Work chat\"."), "sites": ["type": "array", "items": ["type": "string"], "description": "Domains or URLs to put in it."] as JSON],
             required: ["name"]) { args in
            guard let category = blocker.addCategory(named: args["name"] as? String ?? "") else { throw ToolError("Give the category a name.") }
            var invalid: [String] = []
            for raw in args["sites"] as? [String] ?? [] where !blocker.add(site: raw, to: category.id) { invalid.append(raw) }
            var result = blocklist()
            result["created"] = category.id
            if !invalid.isEmpty { result["not_websites"] = invalid }
            return result
        },
        Tool(name: "delete_category", title: "Delete a category",
             description: "Delete one of the user's own categories (built-in ones can only be unblocked).",
             properties: ["category": string("Category name or id.")], required: ["category"], destructive: true) { args in
            let category = try findCategory(args["category"] as? String)
            guard category.isCustom else { throw ToolError("\(category.name) is built in. Use set_category to unblock it instead.") }
            if blocker.isOn(category) { try checkUnlocked() }
            blocker.deleteCategory(category)
            return blocklist()
        },

        // Settings
        Tool(name: "get_settings", title: "Get settings",
             description: "All of Deep End's settings with their current values and what each accepts.",
             readOnly: true, idempotent: true) { _ in settingsSnapshot() },
        Tool(name: "update_settings", title: "Change settings",
             description: "Change one or more settings. Pass only the ones to change; call get_settings to see every key and what it accepts.",
             properties: ["settings": ["type": "object", "description": "Setting keys and new values, e.g. {\"focus_minutes\": 45, \"appearance\": \"dark\"}."] as JSON],
             required: ["settings"], idempotent: true) { args in
            guard let changes = args["settings"] as? JSON, !changes.isEmpty else { throw ToolError("Pass at least one setting.") }
            try applySettings(changes)
            return settingsSnapshot()
        },

        // Music and the window
        Tool(name: "control_music", title: "Control music",
             description: "Play/pause, skip or go back in the music Deep End controls (Spotify, or whatever app is playing).",
             properties: ["action": ["type": "string", "enum": ["play_pause", "next", "previous"], "description": "What to do."] as JSON],
             required: ["action"]) { args in
            let music = MusicController.shared
            switch args["action"] as? String {
            case "play_pause": music.playPause()
            case "next": music.next()
            case "previous": music.previous()
            default: throw ToolError("action must be play_pause, next or previous.")
            }
            return musicState()
        },
        Tool(name: "show", title: "Show Deep End",
             description: "Open the timer popover in the menu bar, or the Settings window, so the user can see it.",
             properties: ["view": ["type": "string", "enum": ["timer", "settings"], "description": "Which to open. Default timer."] as JSON],
             idempotent: true) { args in
            if args["view"] as? String == "settings" { SettingsWindow.show() } else { MenuBarController.shared?.show() }
            return ["shown": args["view"] as? String ?? "timer"]
        },
    ]

    // MARK: Read models

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    private static func phaseName(_ phase: Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .work: "focus"
        case .shortBreak: "short_break"
        case .longBreak: "long_break"
        }
    }

    private static var locked: Bool {
        UserDefaults.standard.bool(forKey: Prefs.Key.lockBlocklist) && TimerModel.live?.phase == .work
    }

    private static func checkUnlocked() throws {
        guard !locked else {
            throw ToolError("The user locked their blocklist for this session (Settings › Lock blocked sites during a session). Sites can be blocked but not unblocked until it ends.")
        }
    }

    static func status() throws -> JSON {
        let timer = try timer
        let goal = Prefs.dailyGoalMinutes
        let focusMinutes = Int(timer.today.focusSeconds / 60)
        var result: JSON = [
            "phase": phaseName(timer.phase),
            "paused": timer.isPaused,
            "title": timer.intention,
            "break_waiting": timer.phase == .idle && timer.pendingBreak != nil,
            "today": [
                "focus_minutes": focusMinutes,
                "sessions_completed": timer.today.sessions,
                "goal_minutes": goal,
                "goal_met": focusMinutes >= goal,
            ] as JSON,
            "blocking": [
                "enabled": blocker.settings.enabled,
                "sites": blocker.blockedSites.count,
                "active_now": timer.phase == .work && blocker.settings.enabled && blocker.helperInstalled,
                "setup_needed": !blocker.helperInstalled,
                "locked": locked,
            ] as JSON,
            "music": musicState(),
            "focus_minutes_setting": Prefs.workMinutes,
        ]
        if timer.phase != .idle {
            result["remaining_seconds"] = Int(timer.remaining.rounded())
            result["length_minutes"] = Int((timer.phaseDuration / 60).rounded())
            if !timer.isPaused { result["ends_at"] = iso.string(from: Date().addingTimeInterval(timer.remaining)) }
        }
        if timer.phase == .work { result["session_number"] = timer.sessionNumber }
        if timer.canContinueSession { result["can_continue_finished_session"] = true }
        return result
    }

    private static func history(days: Int) throws -> JSON {
        let timer = try timer
        let days = min(365, max(1, days))
        let list: [JSON] = (0..<days).map { offset in
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
            let key = DailyStats.keyFormatter.string(from: date)
            let stats = offset == 0 ? timer.today : DailyStats.load(day: key)
            return [
                "date": key,
                "focus_minutes": Int(stats.focusSeconds / 60),
                "sessions_completed": stats.sessions,
                "sessions": stats.entries.map { entry in
                    ["title": entry.intention, "minutes": Int(entry.seconds / 60),
                     "ended_at": iso.string(from: entry.endedAt), "completed": entry.completed] as JSON
                },
            ]
        }
        let total = list.reduce(0) { $0 + ($1["focus_minutes"] as? Int ?? 0) }
        return ["days": list, "total_focus_minutes": total, "daily_goal_minutes": Prefs.dailyGoalMinutes]
    }

    static func blocklist() -> JSON {
        let categories: [JSON] = blocker.allCategories.map { category in
            let on = blocker.isOn(category)
            return [
                "id": category.id,
                "name": category.name,
                "blocked": on,
                "custom": category.isCustom,
                "sites": category.domains.map { ["domain": $0, "blocked": on && !blocker.settings.excludedDomains.contains($0)] as JSON },
            ]
        }
        return [
            "blocking_enabled": blocker.settings.enabled,
            "categories": categories,
            "own_sites": blocker.settings.customSites,
            "blocked_during_sessions": blocker.blockedSites,
            "locked": locked,
            "setup_needed": !blocker.helperInstalled,
        ]
    }

    private static func findCategory(_ query: String?) throws -> BlockCategory {
        let q = (query ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if let match = blocker.allCategories.first(where: { $0.id.lowercased() == q || $0.name.lowercased() == q }) { return match }
        let names = blocker.allCategories.map(\.name).joined(separator: ", ")
        throw ToolError("No category called \"\(query ?? "")\". Categories: \(names).")
    }

    private static func musicState() -> JSON {
        let music = MusicController.shared
        var result: JSON = ["playing": music.isPlaying, "controls_shown": UserDefaults.standard.bool(forKey: Prefs.Key.musicEnabled),
                            "source": Prefs.musicSource.rawValue]
        if let track = music.track { result["track"] = ["title": track.title, "artist": track.artist] }
        return result
    }

    // MARK: Settings

    private enum Kind { case int(ClosedRange<Int>), bool, choice([String]), text }
    private struct Setting { let key: String; let pref: String; let kind: Kind; let about: String }

    private static let settings: [Setting] = [
        .init(key: "focus_minutes", pref: Prefs.Key.workMinutes, kind: .int(1...Prefs.maxWorkMinutes), about: "Default focus session length."),
        .init(key: "short_break_minutes", pref: Prefs.Key.shortBreakMinutes, kind: .int(1...60), about: "Break after a session."),
        .init(key: "long_break_minutes", pref: Prefs.Key.longBreakMinutes, kind: .int(1...90), about: "Longer break every few sessions."),
        .init(key: "sessions_per_long_break", pref: Prefs.Key.sessionsPerLongBreak, kind: .int(1...8), about: "Sessions before a long break."),
        .init(key: "daily_goal_minutes", pref: Prefs.Key.dailyGoalMinutes, kind: .int(15...720), about: "Focus time to aim for each day."),
        .init(key: "focus_and_wallpaper", pref: Prefs.Key.effectsEnabled, kind: .bool, about: "Turn on a Focus mode and change the wallpaper during sessions."),
        .init(key: "hide_desktop_icons", pref: Prefs.Key.hideDesktopIcons, kind: .bool, about: "Hide desktop icons during sessions (restarts Finder)."),
        .init(key: "play_sound", pref: Prefs.Key.playSound, kind: .bool, about: "Play a sound when a session or break ends."),
        .init(key: "show_time_in_menu_bar", pref: Prefs.Key.showTimeInMenuBar, kind: .bool, about: "Show the time left next to the menu bar icon."),
        .init(key: "lock_blocklist", pref: Prefs.Key.lockBlocklist, kind: .bool, about: "During a session, sites can be blocked but not unblocked."),
        .init(key: "appearance", pref: Prefs.Key.appearance, kind: .choice(Appearance.allCases.map(\.rawValue)), about: "Light, dark, or follow the system."),
        .init(key: "music_enabled", pref: Prefs.Key.musicEnabled, kind: .bool, about: "Show music controls in the popover."),
        .init(key: "music_source", pref: Prefs.Key.musicSource, kind: .choice(MusicController.Source.allCases.map(\.rawValue)), about: "Control Spotify, or whatever app is playing."),
        .init(key: "music_on_start", pref: Prefs.Key.musicOnStart, kind: .choice(MusicController.OnStart.allCases.map(\.rawValue)), about: "What music does when a session starts."),
        .init(key: "focus_playlist", pref: Prefs.Key.focusPlaylist, kind: .text, about: "Spotify playlist or album link for music_on_start = playlist."),
        .init(key: "pause_music_on_break", pref: Prefs.Key.pauseMusicOnBreak, kind: .bool, about: "Pause music when a session ends."),
    ]

    private static func settingsSnapshot() -> JSON {
        let d = UserDefaults.standard
        var values: JSON = [:], schema: JSON = [:]
        for s in settings {
            switch s.kind {
            case .int(let range):
                values[s.key] = d.integer(forKey: s.pref)
                schema[s.key] = ["type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound, "description": s.about] as JSON
            case .bool:
                values[s.key] = d.bool(forKey: s.pref)
                schema[s.key] = ["type": "boolean", "description": s.about] as JSON
            case .choice(let options):
                values[s.key] = d.string(forKey: s.pref) ?? ""
                schema[s.key] = ["type": "string", "enum": options, "description": s.about] as JSON
            case .text:
                values[s.key] = d.string(forKey: s.pref) ?? ""
                schema[s.key] = ["type": "string", "description": s.about] as JSON
            }
        }
        return ["settings": values, "accepts": schema]
    }

    private static func applySettings(_ changes: JSON) throws {
        // Check everything first so a bad value changes nothing.
        var writes: [(String, Any)] = []
        for (key, value) in changes {
            guard let s = settings.first(where: { $0.key == key }) else {
                throw ToolError("Unknown setting \"\(key)\". Known: \(settings.map(\.key).joined(separator: ", ")).")
            }
            switch s.kind {
            case .int(let range):
                guard let n = (value as? NSNumber)?.intValue, range.contains(n), !(value is Bool) else {
                    throw ToolError("\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
                }
                writes.append((s.pref, n))
            case .bool:
                guard let b = value as? Bool else { throw ToolError("\(key) must be true or false.") }
                if s.key == "lock_blocklist" && !b { try checkUnlocked() }
                writes.append((s.pref, b))
            case .choice(let options):
                guard let v = value as? String, options.contains(v) else { throw ToolError("\(key) must be one of: \(options.joined(separator: ", ")).") }
                writes.append((s.pref, v))
            case .text:
                guard let v = value as? String else { throw ToolError("\(key) must be text.") }
                writes.append((s.pref, v))
            }
        }
        for (pref, value) in writes { UserDefaults.standard.set(value, forKey: pref) }
        if changes["appearance"] != nil { Appearance.apply() }
    }
}
