import SwiftUI

/// Today, told by shape: the date (click for history), a dot per session against the goal, time so far (click for goal), music.
struct FooterView: View {
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @AppStorage(.dailyGoalMinutes) private var goalMinutes: Int
    @AppStorage(.workMinutes) private var workMinutes: Int
    @AppStorage(.musicEnabled) private var musicEnabled: Bool
    @AppStorage(.askedOpenAtLogin) private var askedOpenAtLogin: Bool
    @AppStorage(.offeredTour) private var offeredTour: Bool
    @Namespace private var planDots
    private static let goalOptions = [60, 120, 180, 240, 300, 360, 480]

    var body: some View {
        // Asked once, in the footer rather than a dialog; the answer can be changed in settings.
        if ui.editingTitle && !ui.suggestions.isEmpty { keyHints } else if !askedOpenAtLogin && !LoginItem.enabled { loginPrompt }
        else if !offeredTour { tourPrompt } else { today }
    }

    /// While recent names show, the footer says how to pick one, so the list itself stays short.
    private var keyHints: some View {
        HStack(spacing: 5) {
            key("↑↓"); Text("choose")
            key("tab").padding(.leading, 10); Text("fill in")
            key("↩").padding(.leading, 10); Text("use")
            key("esc").padding(.leading, 10); Text("cancel")
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.leading, 20).padding(.trailing, 16).frame(height: 44)
    }

    private func key(_ label: String) -> some View {
        Text(label).font(.system(size: 10.5, weight: .semibold)).padding(.horizontal, 5).frame(minWidth: 18, minHeight: 17)
            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Theme.fill))
    }

    private var loginPrompt: some View {
        HStack(spacing: 12) {
            Image(systemName: "power").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
            Text("Open Deep End when you log in?").font(.system(size: 12.5, weight: .medium))
            Spacer(minLength: 8)
            Button("Not now") { askedOpenAtLogin = true }.foregroundStyle(.secondary)
            Button("Turn on") { LoginItem.enabled = true; askedOpenAtLogin = true }.foregroundStyle(Theme.red).fontWeight(.semibold)
        }
        .buttonStyle(.plain).pointerStyle(.link).font(.system(size: 12.5))
        .padding(.leading, 20).padding(.trailing, 16).frame(height: 44)
    }

    /// Offered once; the popover's right-click menu has it after that.
    private var tourPrompt: some View {
        HStack(spacing: 6) {
            Text("New here?").foregroundStyle(.secondary)
            Button("See how it works") { offeredTour = true; withAnimation(Theme.morph) { ui.tourStep = 0 } }.fontWeight(.semibold)
            Spacer(minLength: 8)
            CircleButton(symbol: "xmark", label: "Not now", quiet: true) { offeredTour = true }
        }
        .buttonStyle(.plain).pointerStyle(.link).font(.system(size: 12.5))
        .padding(.leading, 20).padding(.trailing, 12).frame(height: 44)
    }

    private var today: some View {
        // The running session's dot fills up as it goes; that's the only part that changes over time.
        TimelineView(.periodic(from: .now, by: timer.phase == .work ? 5 : 3600)) { context in
            let plan = plan(at: context.date)
            VStack(spacing: 0) {
                row(plan)
                if ui.planOpen { DayPlanView(plan: plan, dots: planDots, goalMet: timer.stats.today.focusSeconds >= TimeInterval(goalMinutes * 60)) }
            }
        }
    }

    private func row(_ plan: SessionPlan) -> some View {
        let goal = TimeInterval(goalMinutes * 60), focus = timer.stats.today.focusSeconds, goalMet = focus >= goal
        return HStack(spacing: 12) {
            DateButton()
            dots(plan, goalMet: goalMet)
            // A hovered dot shows its session; the hovered row shows the goal. "0m" stays hidden until the footer is hovered.
            if let i = ui.hoveredDot, let segment = plan.segments[safe: i] {
                let name = timer.sessionName(at: i)
                detail((name.isEmpty ? "Session \(i + 1)" : name, segment.progressText))
                    // Clear of the + that shows beside the last dot while the row is hovered.
                    .padding(.leading, ui.dotsHovered ? 8 : 0)
                    .transition(.opacity)
            } else if ui.dotsHovered {
                Text(goalSessions == 1 ? "Goal 1 session" : "Goal \(goalSessions) sessions")
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
                    .padding(.leading, 8).transition(.opacity)
            } else if focus >= 60 || goalMet || ui.footerHovered {
                todayTime(focus: focus, goal: goal, goalMet: goalMet).transition(.opacity)
            }
            Spacer(minLength: 8)
            // A hovered session's name gets the music's room; the goal only needs the compact strip.
            if musicEnabled && ui.hoveredDot == nil { MusicStrip(compact: ui.dotsHovered).transition(.asymmetric(insertion: .opacity, removal: .identity)) }
        }
        .padding(.leading, 20).padding(.trailing, 16).frame(height: 44).contentShape(Rectangle())
        .onHover { inside in withAnimation(Theme.spring) { ui.footerHovered = inside } }
        .animation(Theme.spring, value: ui.hoveredDot)
    }

    private func plan(at now: Date) -> SessionPlan {
        let current = timer.phase == .work ? (length: timer.phaseDuration, elapsed: timer.elapsed(at: now), title: timer.intention) : nil
        return SessionPlan(done: timer.stats.today.entries, current: current,
                           sessionLength: TimeInterval(workMinutes * 60), goal: TimeInterval(goalMinutes * 60))
    }

    /// Today's goal as a number of sessions at your focus length.
    private var goalSessions: Int { max(1, Int((Double(goalMinutes) / Double(max(1, workMinutes))).rounded())) }

    private func setGoal(sessions: Int) { goalMinutes = min(12, max(1, sessions)) * max(1, workMinutes) }

    /// The dots, with − and + in the gaps either side while hovered (so nothing moves) to change today's goal.
    /// Clicking them opens today's sessions; hovering lights a pill behind them and brings in the arrow that says so.
    private func dots(_ plan: SessionPlan, goalMet: Bool) -> some View {
        let open = ui.planOpen, lit = ui.dotsHovered && !open
        return HStack(spacing: 2) {
            // While open the dots live in the list's rows, and the arrow takes their place.
            if !open {
                SessionDots(plan: plan, goalMet: goalMet, matched: planDots)
                    .animation(Theme.spring, value: plan)
                    // The hover area reaches into the gaps where − and + appear so they don't vanish.
                    .padding(.vertical, 8).padding(.horizontal, 22)
                    .background(Capsule().fill(Theme.fill).opacity(lit ? 1 : 0).scaleEffect(lit ? 1 : 0.94))
                    .overlay(alignment: .leading) {
                        if lit { goalButton("minus", "One session less", enabled: goalSessions > 1, by: -1).offset(x: 2) }
                    }
                    .overlay(alignment: .trailing) {
                        if lit { goalButton("plus", "One session more", enabled: goalSessions < 12, by: 1).offset(x: -2) }
                    }
            }
            Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 180 : 0))
                .opacity(lit || open ? 1 : 0).offset(x: lit || open ? 0 : -4)
                .frame(width: 14, height: 26)
                .padding(.leading, open ? 22 : 0)
        }
        .padding(.trailing, 4).contentShape(Rectangle())
        .onTapGesture { togglePlan() }
        .onHover { inside in withAnimation(Theme.spring) { ui.dotsHovered = inside } }
        .help(open ? "Hide today's sessions" : "Plan today's sessions")
        .padding(.leading, -22).padding(.trailing, -4)
        // Room for − between the date and the first dot, with the hover pill clear of the date.
        .padding(.leading, 14)
    }

    private func togglePlan() {
        if ui.planOpen { ui.commitNote(timer); ui.selectedSession = nil }
        ui.hoveredDot = nil
        withAnimation(Theme.morph) { ui.planOpen.toggle() }
    }

    private func goalButton(_ symbol: String, _ label: String, enabled: Bool, by step: Int) -> some View {
        CircleButton(symbol: symbol, label: label, iconSize: 10, size: 18, weight: .bold, enabled: enabled, quiet: true) { setGoal(sessions: goalSessions + step) }
            .transition(.opacity)
    }

    private func detail(_ info: (name: String, detail: String)) -> some View {
        HStack(spacing: 5) {
            Text(info.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary).truncationMode(.tail)
            // The length always shows; a long name gives way first.
            Text(info.detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
        }
        // Moving between dots swaps the words at once; a crossfade overprints them.
        .monospacedDigit().lineLimit(1).truncationMode(.tail).layoutPriority(1).contentTransition(.identity)
    }

    /// Time so far. Hovering adds "of 4h"; clicking sets the daily goal.
    private func todayTime(focus: TimeInterval, goal: TimeInterval, goalMet: Bool) -> some View {
        Hoverable { hovered in
            Menu {
                Section("Daily goal") {
                    ForEach(Self.goalOptions, id: \.self) { minutes in
                        Toggle(DailyStats.durationText(TimeInterval(minutes * 60)),
                               isOn: Binding(get: { goalMinutes == minutes }, set: { if $0 { goalMinutes = minutes } }))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(DailyStats.durationText(focus))
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(goalMet ? AnyShapeStyle(Theme.green) : AnyShapeStyle(.primary))
                    if goalMet {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.green)
                            .symbolEffect(.bounce, value: goalMet)
                    }
                    if hovered {
                        Text("of \(DailyStats.durationText(goal))").font(.system(size: 12)).foregroundStyle(.tertiary).transition(.opacity)
                    }
                }
                .monospacedDigit().fixedSize()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).pointerStyle(.link).fixedSize().help("Set your daily goal")
        }
    }
}

/// The date like a tear-off calendar page; hovering turns the month into "History ›", which a click opens.
private struct DateButton: View {
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        Hoverable { hovered in
            Button { ui.historyShown.toggle() } label: {
                HStack(spacing: 6) {
                    Text(Date(), format: .dateTime.day()).font(.system(size: 20, weight: .light)).monospacedDigit().foregroundStyle(.primary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Date(), format: .dateTime.weekday(.abbreviated))
                            .font(.system(size: 9, weight: .heavy)).textCase(.uppercase).tracking(0.4).foregroundStyle(Theme.red)
                        Group {
                            if hovered || ui.historyShown {
                                Text("History ›").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.redLight)
                            } else {
                                Text(Date(), format: .dateTime.month(.abbreviated))
                                    .font(.system(size: 9, weight: .semibold)).textCase(.uppercase).tracking(0.4).foregroundStyle(.tertiary)
                            }
                        }
                        .fixedSize().transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).pointerStyle(.link)
            .help("Your focus history").accessibilityLabel("Today. Open your focus history")
        }
        .popover(isPresented: $ui.historyShown, arrowEdge: .top) { HistoryView(stats: timer.stats) }
    }
}

/// A dot per session in today's plan: filled when done, filling while running, hollow for the rest of the goal; all green once met.
struct SessionDots: View {
    let plan: SessionPlan
    var goalMet = false
    /// Each dot travels to its row when today's sessions open.
    let matched: Namespace.ID
    @Environment(PopoverState.self) private var ui
    /// More than this and the rest collapse into "+N".
    static let maxDots = 8

    var body: some View {
        let segments = Array(plan.segments.prefix(Self.maxDots)), hidden = plan.segments.count - segments.count
        HStack(spacing: 6) {
            ForEach(segments.indices, id: \.self) { i in
                SessionDot(kind: segments[i].kind, goalMet: goalMet)
                    .frame(width: 10, height: 10)
                    .matchedGeometryEffect(id: i, in: matched)
                    .scaleEffect(ui.hoveredDot == i ? 1.35 : 1)
                    .opacity(ui.hoveredDot == nil || ui.hoveredDot == i ? 1 : 0.55)
                    // A bigger target than the 10pt dot, so it's easy to land on.
                    .padding(3).contentShape(Rectangle()).padding(-3)
                    .onHover { inside in
                        withAnimation(Theme.spring) { if inside { ui.hoveredDot = i } else if ui.hoveredDot == i { ui.hoveredDot = nil } }
                    }
            }
            if hidden > 0 { Text("+\(hidden)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(plan.doneCount) of \(plan.segments.count) sessions done today")
    }

}

/// One session as a dot: filled when done, a pie while running, a ring still to come.
struct SessionDot: View {
    let kind: SessionPlan.Kind
    var goalMet = false
    var body: some View {
        switch kind {
        case .done: Circle().fill(goalMet ? Theme.green : Theme.red)
        case .current(let progress):
            ZStack {
                Circle().strokeBorder(Theme.red, lineWidth: 1.6)
                PieSlice(fraction: max(0.04, min(1, progress))).fill(Theme.red).padding(2.6)
            }
        case .next, .planned: Circle().strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1.5)
        }
    }
}

private struct PieSlice: Shape {
    var fraction: Double
    var animatableData: Double { get { fraction } set { fraction = newValue } }
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.move(to: c)
        p.addArc(center: c, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// The track and its art, no card. Hovering swaps the waveform for ⏮ ⏯ ⏭; with nothing to show it offers to play.
struct MusicStrip: View {
    /// Just the art and waveform, leaving room for a hovered session's details.
    var compact = false
    @AppStorage(.focusPlaylist) private var playlist: String
    private var music: MusicController { .shared }

    var body: some View {
        Hoverable { hovered in
            HStack(spacing: 8) {
                if let track = music.track {
                    if !compact {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(track.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary)
                            Text(track.artist).font(.system(size: 10.5)).foregroundStyle(hovered ? .secondary : .tertiary)
                        }
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: 110, alignment: .trailing).transition(.opacity)
                    }
                    artwork(track)
                    controls(expanded: hovered)
                } else if compact {
                    controls(expanded: false)
                } else {
                    Button { music.playPause() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 9, weight: .bold))
                            Text(music.isPlaying ? "Pause" : music.usesSpotify && MusicController.spotifyURI(from: playlist) != nil ? "Play focus music" : "Play music")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(hovered ? .primary : .secondary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).pointerStyle(.link)
                    if hovered && music.isPlaying { controls(expanded: true) }
                }
            }
            .animation(Theme.spring, value: hovered).animation(Theme.spring, value: compact).animation(Theme.spring, value: music.track)
        }
    }

    @ViewBuilder
    private func controls(expanded: Bool) -> some View {
        if expanded {
            HStack(spacing: 0) {
                CircleButton(symbol: "backward.fill", label: "Previous track") { music.previous() }
                CircleButton(symbol: music.isPlaying ? "pause.fill" : "play.fill", label: music.isPlaying ? "Pause music" : "Play music", iconSize: 11) { music.playPause() }
                CircleButton(symbol: "forward.fill", label: "Next track") { music.next() }
            }
            .padding(.trailing, -5).transition(.opacity)
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(music.isPlaying ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating, isActive: music.isPlaying)
                .frame(width: 18).transition(.opacity)
        }
    }

    private func artwork(_ track: MusicController.Track) -> some View {
        Group {
            if let url = track.artworkURL {
                AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Theme.fill }
            } else {
                ZStack {
                    Theme.fill
                    Image(systemName: "music.note").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous)).opacity(music.isPlaying ? 1 : 0.6)
    }
}
