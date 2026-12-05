import AppKit

/// The MCP protocol and every tool agents can call. Each tool is a thin layer over
/// the same commands the popover and deepwork:// links use.
@MainActor
enum AgentTools {
    typealias JSON = [String: Any]

    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let instructions = """
    Deep End is the user's focus timer for macOS. A focus session counts down, blocks \
    distracting websites, and can turn on a Focus mode and a calm wallpaper; breaks \
    follow sessions, and focus time is logged against a daily goal. Call get_status \
    first to see what's happening. Don't start, end, pause or extend a session unless \
    the user asks for it: an unexpected change interrupts their focus.
    """

    /// One JSON-RPC request in, one response out (nil for notifications).
    static func handle(_ line: Data) -> Data? {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? JSON else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = request["id"] else { return nil }
        let method = request["method"] as? String ?? "", params = request["params"] as? JSON ?? [:]
        func result(_ value: Any) -> Data? { encode(["jsonrpc": "2.0", "id": id, "result": value]) }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return result(["protocolVersion": supportedVersions.contains(asked) ? asked : supportedVersions[0],
                           "capabilities": ["tools": ["listChanged": false]],
                           "serverInfo": ["name": "deep-end", "title": "Deep End", "version": Updater.currentVersion],
                           "instructions": instructions] as JSON)
        case "ping": return result(JSON())
        case "tools/list": return result(["tools": tools.map(\.definition)])
        case "tools/call": return result(call(params["name"] as? String ?? "", params["arguments"] as? JSON ?? [:]))
        default: return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]])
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
        } catch {
            return ["content": [["type": "text", "text": (error as? ToolError)?.message ?? "\(error)"]], "isError": true]
        }
    }

    struct Tool {
        let name: String, title: String, description: String
        var properties: JSON = [:]
        var required: [String] = []
        var readOnly = false, destructive = false, idempotent = false
        let run: (JSON) throws -> JSON

        var definition: JSON {
            ["name": name, "title": title, "description": description,
             "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as JSON,
             "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": destructive,
                             "idempotentHint": idempotent, "openWorldHint": false] as JSON]
        }
    }

    // Schema helpers
    private static func int(_ description: String, min: Int, max: Int) -> JSON {
        ["type": "integer", "minimum": min, "maximum": max, "description": description]
    }
    private static func string(_ description: String) -> JSON { ["type": "string", "description": description] }
    private static func bool(_ description: String) -> JSON { ["type": "boolean", "description": description] }
    private static func choice(_ options: [String], _ description: String) -> JSON { ["type": "string", "enum": options, "description": description] }
    private static func sites(_ description: String, min: Bool = true) -> JSON {
        ["type": "array", "items": ["type": "string"], "description": description].merging(min ? ["minItems": 1] : [:]) { $1 }
    }

    private static var timer: TimerModel {
        get throws {
            guard let timer = TimerModel.live else { throw ToolError("Deep End is still starting. Try again in a moment.") }
            return timer
        }
    }
    private static var blocker: SiteBlocker { SiteBlocker.shared }

    /// Runs a timer command, then answers with the status.
    private static func timerTool(_ body: @escaping (TimerModel, JSON) throws -> Void) -> (JSON) throws -> JSON {
        { args in try body(try timer, args); return try status() }
    }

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
             properties: ["minutes": int("Length in minutes. Defaults to the user's focus length.", min: 1, max: Pref.maxWorkMinutes),
                          "title": string("What the session is for, e.g. \"Write the Q4 plan\". Keeps the last title if omitted.")],
             run: timerTool { timer, args in try timer.start(minutes: args["minutes"] as? Int, title: args["title"] as? String) }),
        Tool(name: "pause", title: "Pause", description: "Pause the running focus session or break.", idempotent: true,
             run: timerTool { timer, _ in try timer.requireRunning(); timer.pause() }),
        Tool(name: "resume", title: "Resume", description: "Resume a paused focus session or break.", idempotent: true,
             run: timerTool { timer, _ in try timer.requireRunning(); timer.resume() }),
        Tool(name: "end_session", title: "End the session",
             description: "Stop the current focus session or break now. Focus time so far is logged as an early finish; blocking, Focus mode and the wallpaper are switched back.",
             destructive: true) { _ in
            let timer = try timer
            try timer.requireRunning()
            let logged = timer.phase == .work ? timer.elapsed() : 0
            timer.stop()
            return try status().merging(["logged_minutes": Int(logged / 60)]) { $1 }
        },
        Tool(name: "skip_to_break", title: "Skip to the break",
             description: "End the focus session early (logged as an early finish) and start its break straight away.",
             run: timerTool { timer, _ in
                 guard timer.phase == .work else { throw ToolError("Only a focus session can be skipped to its break.") }
                 timer.skip()
             }),
        Tool(name: "add_time", title: "Add or remove time",
             description: "Lengthen (positive) or shorten (negative) what's running. Right after a session finishes, a positive amount carries it on as one longer session.",
             properties: ["minutes": int("Minutes to add; negative to take away.", min: -Pref.maxWorkMinutes, max: Pref.maxWorkMinutes)],
             required: ["minutes"], run: timerTool { timer, args in try timer.addTime(args["minutes"] as? Int ?? 0) }),
        Tool(name: "set_time_remaining", title: "Set time left",
             description: "Set exactly how long is left in the running session or break.",
             properties: ["minutes": int("Minutes left.", min: 1, max: Pref.maxWorkMinutes)], required: ["minutes"], idempotent: true,
             run: timerTool { timer, args in try timer.requireRunning(); timer.setRemaining(TimeInterval((args["minutes"] as? Int ?? 1) * 60)) }),
        Tool(name: "rename_session", title: "Rename the session",
             description: "Change what the current (or next) session is called. It's saved with the session in history.",
             properties: ["title": string("The new title.")], required: ["title"], idempotent: true,
             run: timerTool { timer, args in timer.intention = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }),
        Tool(name: "start_break", title: "Start the break",
             description: "Start the break that's waiting after a finished session.",
             run: timerTool { timer, _ in
                 guard timer.breakReady else { throw ToolError("No break is waiting. A break is offered when a session finishes.") }
                 timer.startBreak()
             }),
        Tool(name: "skip_break", title: "Skip the break",
             description: "Skip the waiting break, or end the break that's running, and get ready for the next session.",
             run: timerTool { timer, _ in
                 if timer.phase.isBreak { timer.stop() } else if timer.pendingBreak != nil { timer.skipBreak() } else { throw ToolError("There's no break to skip.") }
             }),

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
            let category = try findCategory(args["category"] as? String), blocked = args["blocked"] as? Bool ?? true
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
            return blocklist().merging(["blocked": added].merging(invalid.isEmpty ? [:] : ["not_websites": invalid]) { $1 }) { $1 }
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
                if BlockCategory.builtIn.contains(where: { $0.domains.contains(domain) }) { blocker.settings.excludedDomains.insert(domain); found = true }
                if found { unblocked.append(domain) } else { notFound.append(raw) }
            }
            return blocklist().merging(["unblocked": unblocked].merging(notFound.isEmpty ? [:] : ["not_on_the_list": notFound]) { $1 }) { $1 }
        },
        Tool(name: "create_category", title: "Create a category",
             description: "Make a new category of sites the user can block as a group. It starts blocked.",
             properties: ["name": string("Category name, e.g. \"Work chat\"."), "sites": sites("Domains or URLs to put in it.", min: false)],
             required: ["name"]) { args in
            guard let category = blocker.addCategory(named: args["name"] as? String ?? "") else { throw ToolError("Give the category a name.") }
            let invalid = (args["sites"] as? [String] ?? []).filter { !blocker.add(site: $0, to: category.id) }
            return blocklist().merging(["created": category.id].merging(invalid.isEmpty ? [:] : ["not_websites": invalid]) { $1 }) { $1 }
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
             properties: ["action": choice(["play_pause", "next", "previous"], "What to do.")], required: ["action"]) { args in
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
             properties: ["view": choice(["timer", "settings"], "Which to open. Default timer.")], idempotent: true) { args in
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

    private static func checkUnlocked() throws {
        guard !blocker.isLocked else {
            throw ToolError("The user locked their blocklist for this session (Settings › Lock blocked sites during a session). Sites can be blocked but not unblocked until it ends.")
        }
    }

    static func status() throws -> JSON {
        let timer = try timer, goal = Pref.dailyGoal
        let focusMinutes = Int(timer.stats.today.focusSeconds / 60)
        var result: JSON = [
            "phase": timer.phase.agentName,
            "paused": timer.isPaused,
            "title": timer.intention,
            "break_waiting": timer.breakReady,
            "today": ["focus_minutes": focusMinutes, "sessions_completed": timer.stats.today.sessions,
                      "goal_minutes": goal, "goal_met": focusMinutes >= goal] as JSON,
            "blocking": ["enabled": blocker.settings.enabled, "sites": blocker.blockedSites.count,
                         "active_now": timer.phase == .work && blocker.settings.enabled && blocker.helperInstalled,
                         "setup_needed": !blocker.helperInstalled, "locked": blocker.isLocked] as JSON,
            "music": musicState(),
            "focus_minutes_setting": Pref.workMinutes.int,
        ]
        if timer.phase != .idle {
            result["remaining_seconds"] = Int(timer.remaining().rounded())
            result["length_minutes"] = Int((timer.phaseDuration / 60).rounded())
            if !timer.isPaused { result["ends_at"] = iso.string(from: Date().addingTimeInterval(timer.remaining())) }
        }
        if timer.phase == .work { result["session_number"] = timer.sessionNumber }
        if timer.canContinueSession { result["can_continue_finished_session"] = true }
        return result
    }

    private static func history(days: Int) throws -> JSON {
        let stats = try timer.stats
        let list: [JSON] = (0..<min(365, max(1, days))).map { offset in
            let day = stats.day(offset)
            return ["date": day.day, "focus_minutes": Int(day.focusSeconds / 60), "sessions_completed": day.sessions,
                    "sessions": day.entries.map { ["title": $0.intention, "minutes": Int($0.seconds / 60),
                                                   "ended_at": iso.string(from: $0.endedAt), "completed": $0.completed] as JSON }]
        }
        let total = list.reduce(0) { $0 + ($1["focus_minutes"] as? Int ?? 0) }
        return ["days": list, "total_focus_minutes": total, "daily_goal_minutes": Pref.dailyGoal]
    }

    static func blocklist() -> JSON {
        [
            "blocking_enabled": blocker.settings.enabled,
            "categories": blocker.allCategories.map { category in
                let on = blocker.isOn(category)
                return ["id": category.id, "name": category.name, "blocked": on, "custom": category.isCustom,
                        "sites": category.domains.map { ["domain": $0, "blocked": on && !blocker.settings.excludedDomains.contains($0)] as JSON }] as JSON
            },
            "own_sites": blocker.settings.customSites,
            "blocked_during_sessions": blocker.blockedSites,
            "locked": blocker.isLocked,
            "setup_needed": !blocker.helperInstalled,
        ]
    }

    private static func findCategory(_ query: String?) throws -> BlockCategory {
        let q = (query ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if let match = blocker.allCategories.first(where: { $0.id.lowercased() == q || $0.name.lowercased() == q }) { return match }
        throw ToolError("No category called \"\(query ?? "")\". Categories: \(blocker.allCategories.map(\.name).joined(separator: ", ")).")
    }

    private static func musicState() -> JSON {
        let music = MusicController.shared
        var result: JSON = ["playing": music.isPlaying, "controls_shown": Pref.musicEnabled.bool,
                            "source": (MusicController.Source(rawValue: Pref.musicSource.string) ?? .spotify).rawValue]
        if let track = music.track { result["track"] = ["title": track.title, "artist": track.artist] }
        return result
    }

    // MARK: Settings (described by the Pref registry)

    private static var agentSettings: [(pref: Pref, key: String, kind: Pref.Kind, about: String)] {
        Pref.allCases.compactMap { pref in pref.agent.map { (pref, $0.key, $0.kind, $0.about) } }
    }

    private static func settingsSnapshot() -> JSON {
        var values: JSON = [:], schema: JSON = [:]
        for s in agentSettings {
            switch s.kind {
            case .int(let range):
                values[s.key] = s.pref.int
                schema[s.key] = int(s.about, min: range.lowerBound, max: range.upperBound)
            case .bool:
                values[s.key] = s.pref.bool
                schema[s.key] = bool(s.about)
            case .choice(let options):
                values[s.key] = s.pref.string
                schema[s.key] = choice(options, s.about)
            case .text:
                values[s.key] = s.pref.string
                schema[s.key] = string(s.about)
            }
        }
        return ["settings": values, "accepts": schema]
    }

    private static func applySettings(_ changes: JSON) throws {
        // Check everything first so a bad value changes nothing.
        var writes: [(Pref, Any)] = []
        for (key, value) in changes {
            guard let s = agentSettings.first(where: { $0.key == key }) else {
                throw ToolError("Unknown setting \"\(key)\". Known: \(agentSettings.map(\.key).joined(separator: ", ")).")
            }
            switch s.kind {
            case .int(let range):
                guard let n = (value as? NSNumber)?.intValue, range.contains(n), !(value is Bool) else {
                    throw ToolError("\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
                }
                writes.append((s.pref, n))
            case .bool:
                guard let b = value as? Bool else { throw ToolError("\(key) must be true or false.") }
                if s.pref == .lockBlocklist && !b { try checkUnlocked() }
                writes.append((s.pref, b))
            case .choice(let options):
                guard let v = value as? String, options.contains(v) else { throw ToolError("\(key) must be one of: \(options.joined(separator: ", ")).") }
                writes.append((s.pref, v))
            case .text:
                guard let v = value as? String else { throw ToolError("\(key) must be text.") }
                writes.append((s.pref, v))
            }
        }
        for (pref, value) in writes { pref.set(value) }
        if changes["appearance"] != nil { Appearance.apply() }
    }
}
