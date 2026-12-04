import SwiftUI

/// Sample states for checking the design without clicking through the menu bar.
///
///   DeepWorkTimer --preview           opens a window showing every state live
///                                     (the only way to see Liquid Glass, which
///                                     the system compositor draws)
///   DeepWorkTimer --snapshot <dir>    renders states to PNGs and exits
///                                     (no glass; native controls are placeholders)
@MainActor
enum DesignPreview {
    static var previewRequested: Bool { CommandLine.arguments.contains("--preview") }

    private static func scenarios() -> [(String, TimerModel)] {
        let now = Date()
        let today = DailyStats(day: DailyStats.todayKey, sessions: 2, focusSeconds: 6900, entries: [
            .init(intention: "Outline the Q4 planning doc", seconds: 3000, endedAt: now.addingTimeInterval(-9000), completed: true),
            .init(intention: "Refactor auth middleware", seconds: 3000, endedAt: now.addingTimeInterval(-1800), completed: true),
        ])
        let week = [today]
        return [
            ("idle", .preview(phase: .idle, cycle: 2, today: today, week: week)),
            ("work", .preview(phase: .work, remaining: 1884, total: 3000, cycle: 2,
                              intention: "Write the Q4 planning doc", today: today, week: week)),
            ("paused", .preview(phase: .work, remaining: 1203, total: 3000, paused: true, cycle: 2,
                                intention: "Write the Q4 planning doc", today: today, week: week)),
            ("break-ready", .preview(phase: .idle, cycle: 2, intention: "Write the Q4 planning doc", pendingBreak: .shortBreak,
                                     today: today, week: week)),
            ("break", .preview(phase: .shortBreak, remaining: 412, total: 600, cycle: 1, today: today, week: week)),
        ]
    }

    // MARK: --preview

    private static var window: NSWindow?

    static func showWindow() {
        NSApp.setActivationPolicy(.regular)
        let models = scenarios()
        func column(_ scheme: ColorScheme) -> some View {
            VStack(spacing: 18) {
                ForEach(models.indices, id: \.self) { popover(models[$0].1) }
            }
            .padding(24)
            .background(scheme == .dark ? Color(white: 0.1) : Color(white: 0.9))
            .environment(\.colorScheme, scheme)
        }
        let content = HStack(spacing: 0) {
            column(.light)
            column(.dark)
            VStack(spacing: 18) {
                HStack(alignment: .top, spacing: 18) {
                    QuickSettingsView().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14)).environment(\.colorScheme, .light)
                    QuickSettingsView().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14)).environment(\.colorScheme, .dark)
                }
                BlockPickerView().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14)).environment(\.colorScheme, .light)
                BlockPickerView().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14)).environment(\.colorScheme, .dark)
            }
            .padding(24)
            .background(Color(white: 0.5))
        }

        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Deep End — Design Preview"
        window.contentView = hosting
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window
        NSLog("DWT preview window size: %@ visible: %d", NSStringFromSize(hosting.fittingSize), window.isVisible ? 1 : 0)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Mimics the menu bar popover's rounded window around the content.
    private static func popover(_ model: TimerModel) -> some View {
        MenuContentView()
            .environmentObject(model)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 14, y: 6)
    }

    /// Plausible fake focus history for previews.
    static func sampleHistory() -> [String: DailyStats] {
        var generator = SystemRandomNumberGenerator()
        let topics = ["Phys HW", "Q4 planning doc", "Thesis chapter 3", "Refactor auth", "Reading", ""]
        let cal = Calendar.current
        var out: [String: DailyStats] = [:]
        for offset in 0..<(HistoryView.weeks * 7) {
            let date = cal.date(byAdding: .day, value: -offset, to: Date())!
            let weekend = cal.isDateInWeekend(date)
            guard offset < 5 || Int.random(in: 0..<10, using: &generator) < (weekend ? 4 : 8) else { continue }
            var stats = DailyStats(day: DailyStats.key(for: date))
            var clock = cal.date(bySettingHour: 9, minute: Int.random(in: 0..<40, using: &generator), second: 0, of: date)!
            for _ in 0..<Int.random(in: 1...4, using: &generator) {
                let seconds = TimeInterval([25, 45, 50, 50, 90].randomElement(using: &generator)! * 60)
                clock = clock.addingTimeInterval(seconds)
                let completed = Int.random(in: 0..<10, using: &generator) < 8
                let topic = offset < 7 ? topics[min(Int.random(in: 0..<9, using: &generator) / 2, topics.count - 1)] : topics.randomElement(using: &generator)!
                stats.entries.append(.init(intention: topic, seconds: seconds, endedAt: clock, completed: completed))
                stats.focusSeconds += seconds
                if completed { stats.sessions += 1 }
                clock = clock.addingTimeInterval(TimeInterval(Int.random(in: 10...90, using: &generator) * 60))
            }
            out[stats.day] = stats
        }
        return out
    }

    // MARK: --snapshot

    static func snapshotIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var views: [(String, AnyView)] = scenarios().map { name, model in
            (name, AnyView(MenuContentView().environmentObject(model)))
        }
        let plan = SessionPlan(done: [.init(seconds: 3000, completed: true, title: "Phys HW"),
                                      .init(seconds: 900, completed: false, title: "Essay outline")],
                               current: (length: 1500, elapsed: 600, title: "Physics HW"),
                               sessionLength: 1500, goal: 10800)
        for i in [0, 1, 2, 3] {
            views.append(("bar-hover-\(i)", AnyView(SessionBar(plan: plan, hovering: i).frame(width: 260).padding(.top, 34).padding(16))))
        }
        let sample = sampleHistory()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        views.append(("history", AnyView(HistoryView(days: sample))))
        views.append(("history-hover", AnyView(HistoryView(days: sample, hovering: yesterday))))
        views.append(("history-dark", AnyView(HistoryView(days: sample).background(Color(white: 0.12)).environment(\.colorScheme, .dark))))
        views.append(("history-empty", AnyView(HistoryView(days: [:]))))

        // Every built-in site's logo as the app draws it, plus the picker, in both looks.
        views.append(("logos-dark", AnyView(LogoSheet().background(Color(white: 0.16)).environment(\.colorScheme, .dark))))
        views.append(("logos-light", AnyView(LogoSheet().background(Color(white: 0.97)))))
        views.append(("picker-dark", AnyView(BlockPickerView().background(Color(white: 0.16)).environment(\.colorScheme, .dark))))
        views.append(("picker-agents", AnyView(Form { AgentsSection() }.formStyle(.grouped).frame(width: 460)
            .background(Color(white: 0.16)).environment(\.colorScheme, .dark))))
        views.append(("picker-locked", AnyView(BlockPickerView(lockedUntil: Date().addingTimeInterval(1800))
            .background(Color(white: 0.16)).environment(\.colorScheme, .dark))))

        // Last, since they change the shared music state.
        let focusing = scenarios().first { $0.0 == "work" }!.1
        let track = MusicController.Track(title: "Weightless", artist: "Marconi Union", artworkURL: nil)
        views.append(("music-playing", AnyView(MenuContentView().environmentObject(focusing))))
        views.append(("music-hover", AnyView(MenuContentView(musicExpanded: true).environmentObject(focusing))))
        let recents = [RecentTitle(title: "Phys 200 Study", seconds: 11400, lastUsed: Date()),
                       RecentTitle(title: "Phys HW set 7", seconds: 6000, lastUsed: Date().addingTimeInterval(-86400)),
                       RecentTitle(title: "Q4 planning doc", seconds: 18000, lastUsed: Date().addingTimeInterval(-172800))]
        let idle = scenarios().first { $0.0 == "idle" }!.1
        views.append(("picker-name-edit", AnyView(MenuContentView(editingTitle: "Ph", recents: recents).environmentObject(idle)
            .background(Color(white: 0.16)).environment(\.colorScheme, .dark))))
        views.append(("goal-hover", AnyView(MenuContentView(hoveringGoal: true).environmentObject(focusing))))
        views.append(("goal-dot-hover", AnyView(MenuContentView(hoveringDot: 4, hoveringGoal: true).environmentObject(focusing))))
        views.append(("dot-hover-done", AnyView(MenuContentView(hoveringDot: 0).environmentObject(focusing))))
        views.append(("dot-hover-now", AnyView(MenuContentView(hoveringDot: 2).environmentObject(focusing))))

        for (name, view) in views {
            if name == "music-playing" { MusicController.shared.preview(track: track, playing: true) }
            // ImageRenderer can't draw scroll views or AppKit controls; a real hosting view can.
            if name.hasPrefix("picker") {
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = NSAppearance(named: .darkAqua)
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
                }
                continue
            }
            let renderer = ImageRenderer(content: view.background(Color.white).environment(\.colorScheme, .light))
            renderer.scale = 2
            guard let cg = renderer.cgImage else { continue }
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                .write(to: dir.appendingPathComponent("\(name).png"))
        }
        print("Snapshots written to \(dir.path)")
        exit(0)
    }
}

/// Each category's logo stack and every site's logo, for checking them by eye.
private struct LogoSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(BlockCategory.builtIn) { category in
                HStack(spacing: 14) {
                    Text(category.name).font(.system(size: 11, weight: .semibold)).frame(width: 60, alignment: .leading)
                    SiteIconStack(domains: SiteIconStore.distinct(category.domains, limit: 3), size: 18)
                        .frame(width: 50, alignment: .leading)
                    HStack(spacing: 6) {
                        ForEach(category.domains, id: \.self) { SiteIcon(domain: $0, size: 18) }
                    }
                }
            }
        }
        .padding(16)
    }
}
