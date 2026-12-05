import SwiftUI

/// The popover's UI state. It lives outside the views (which only exist while the
/// popover is open), so an edit in progress is kept when the popover closes.
@MainActor @Observable
final class PopoverState {
    var isOpen = false
    var editingTime = false
    var timeDraft = ""
    var editingTitle = false
    var titleDraft = ""
    /// Recent names to suggest while renaming, and the one picked with the arrow keys.
    var recents: [RecentTitle] = []
    var selected: Int?
    /// "End" was clicked: the buttons ask to confirm before the session is cut short.
    var confirmEnd = false
    var blocklistShown = false
    var quickSettingsShown = false
    var historyShown = false
    /// The session dot under the pointer, whether the pointer is on the row of dots
    /// (or its − / +), and whether it's anywhere over the footer.
    var hoveredDot: Int?
    var dotsHovered = false
    var footerHovered = false
    /// What the hovered "10 more minutes" / "Skip break" link does.
    var choiceHint: String?

    /// Typing in a field: single-key shortcuts (Space, =, -) must not fire.
    var editingText: Bool { editingTime || editingTitle }

    func willClose(timer: TimerModel) {
        if editingTitle { commitTitle(timer) }
    }

    func beginTitleEdit(_ timer: TimerModel) {
        titleDraft = timer.intention
        recents = timer.stats.recentTitles()
        selected = nil
        editingTitle = true
    }

    func commitTitle(_ timer: TimerModel) {
        timer.intention = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        editingTitle = false
    }

    /// Recent session names matching what's typed, most recent first.
    var suggestions: [RecentTitle] {
        let draft = titleDraft.trimmingCharacters(in: .whitespaces)
        return Array(recents.filter {
            $0.title.caseInsensitiveCompare(draft) != .orderedSame && (draft.isEmpty || $0.title.localizedCaseInsensitiveContains(draft))
        }.prefix(3))
    }
}

/// What each state of the timer shows, in one place.
@MainActor
struct Presentation {
    let phase: Phase, paused: Bool, breakReady: Bool
    let accent: Color, title: String, primaryTitle: String, primarySymbol: String, primaryHelp: String

    init(_ timer: TimerModel) {
        phase = timer.phase
        paused = timer.isPaused
        breakReady = timer.breakReady
        let name = timer.intention.isEmpty ? "Deep Work" : timer.intention
        accent = phase.isBreak || breakReady ? Theme.green : Theme.red
        switch phase {
        case .idle where breakReady:
            (title, primaryTitle, primarySymbol, primaryHelp) = (timer.pendingBreak == .longBreak ? "Long break time" : "Break time",
                                                                "Start break", "cup.and.saucer.fill", "Start your break  ↩")
        case .idle: (title, primaryTitle, primarySymbol, primaryHelp) = (name, "Start", "play.fill", "Start  ↩")
        case .work: (title, primaryTitle, primarySymbol, primaryHelp) = (name, paused ? "Resume" : "Pause", paused ? "play.fill" : "pause.fill", "Pause or resume  Space")
        case .shortBreak, .longBreak:
            (title, primaryTitle, primarySymbol, primaryHelp) = (phase == .shortBreak ? "Break" : "Long Break", "Skip", "forward.end.fill", "Skip the rest of this break")
        }
    }

    /// The time and the session's name can be edited before a session and during one.
    var editable: Bool { (phase == .idle && !breakReady) || phase == .work }
}

/// The menu bar popover: the dial on the left, three rows on the right (title,
/// status, buttons). Every state keeps the same rows so Start turns into Pause
/// in place without the layout jumping.
struct MenuContentView: View {
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = Presentation(timer)
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                DialView(p: p).frame(width: DialView.size, height: DialView.size)
                VStack(alignment: .leading, spacing: p.phase == .work ? 16 : 12) {
                    TitleView(p: p).zIndex(1)
                    if p.phase.isBreak { BreakTip(accent: p.accent) }
                    ActionsView(p: p)
                    if p.breakReady { BreakChoices() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.top, 20)
            .padding(.bottom, 16)
            Divider().opacity(0.6)
            FooterView()
        }
        .frame(width: 420)
        // The menu bar window is translucent; in light mode a dark wallpaper (like the
        // focus one) shows through as murky grey. A mostly-white layer keeps contrast crisp.
        .background(colorScheme == .light ? Color.white.opacity(0.86) : .clear)
        .overlay(alignment: .topTrailing) { SettingsButton().padding(8) }
        .tint(Theme.red)
        .animation(Theme.morph, value: p.phase)
        .animation(Theme.morph, value: p.paused)
        .animation(Theme.morph, value: ui.confirmEnd)
        .onChange(of: p.phase) { ui.confirmEnd = false; ui.editingTime = false; ui.editingTitle = false }
        .background { HiddenShortcuts(p: p) }
        // A click anywhere that isn't a control ends editing (and keeps what was typed).
        .background(Color.clear.contentShape(Rectangle()).onTapGesture {
            if ui.editingTitle { ui.commitTitle(timer) }
            if ui.editingTime { ui.editingTime = false }
        })
        .contextMenu {
            Button("Settings…") { SettingsWindow.show() }
            Divider()
            Button("Quit Deep End") { NSApp.terminate(nil) }
        }
    }
}

// MARK: Dial

private struct DialView: View {
    let p: Presentation
    static let size: CGFloat = 148
    /// Focus time is shown on a fixed 120-minute face, like a kitchen timer, so the dial
    /// you set is the dial that drains. Breaks fill the whole face.
    static let minutes = Double(Pref.maxWorkMinutes)

    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @AppStorage(.workMinutes) private var workMinutes: Int
    @FocusState private var fieldFocused: Bool

    var body: some View {
        // Only the dial redraws each second, and only while the popover is open.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date, remaining = timer.remaining(at: now)
            ZStack {
                // While running, the knob only shows on hover so the dial doesn't look like a slider.
                TimerRing(fraction: fraction(remaining, now), tint: p.accent, onDrag: dragAction,
                          dragThreshold: p.phase == .idle ? 0 : 4, knobOnHover: p.phase == .work)
                    .opacity(p.paused ? 0.5 : 1)
                    .animation(.interactiveSpring, value: workMinutes)
                VStack(spacing: 4) {
                    if ui.editingTime { timeField } else { timeLabel(timeText(remaining)) }
                    let caption = ui.editingTime ? "Minutes · ↩" : caption(remaining, now)
                    Text(caption)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .tracking(0.3)
                        .contentTransition(.numericText())
                        .animation(.snappy, value: caption)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func fraction(_ remaining: TimeInterval, _ now: Date) -> Double {
        switch p.phase {
        case .idle: p.breakReady ? 1 : Double(workMinutes) / Self.minutes
        case .work: remaining / (Self.minutes * 60)
        case .shortBreak, .longBreak: 1 - timer.progress(at: now)
        }
    }

    private var dragAction: ((Double) -> Void)? {
        switch p.phase {
        case .idle where p.breakReady, .shortBreak, .longBreak: nil
        case .idle: { setMinutes(at: $0, current: workMinutes, step: 5) { workMinutes = $0 } }
        case .work: { setMinutes(at: $0, current: Int((timer.remaining() / 60).rounded()), step: 1) { timer.setRemaining(TimeInterval($0 * 60)) } }
        }
    }

    /// Minutes for a dial position, without wrapping past 12 o'clock.
    private func setMinutes(at fraction: Double, current: Int, step: Int, apply: (Int) -> Void) {
        let max = Pref.maxWorkMinutes
        var minutes = Int((fraction * Self.minutes / Double(step)).rounded()) * step
        if current >= max - 20 && minutes <= 20 { minutes = max }
        if current <= 20 && minutes >= max - 20 { minutes = step }
        minutes = min(max, Swift.max(step, minutes))
        guard minutes != current else { return }
        apply(minutes)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func timeText(_ remaining: TimeInterval) -> String {
        if p.breakReady { return TimerModel.format(TimeInterval(timer.pendingBreakMinutes() * 60)) }
        return TimerModel.format(p.phase == .idle ? TimeInterval(workMinutes * 60) : remaining)
    }

    /// Under the time: when it ends. Before a session, when it would end if you started now.
    private func caption(_ remaining: TimeInterval, _ now: Date) -> String {
        let end = now.addingTimeInterval(p.phase == .idle ? TimeInterval(workMinutes * 60) : remaining).formatted(date: .omitted, time: .shortened)
        switch p.phase {
        case .idle: return p.breakReady ? "Break" : "Ends at \(end)"
        case .work: return p.paused ? "Paused" : "Ends at \(end)"
        case .shortBreak, .longBreak: return p.paused ? "Paused" : "Back at \(end)"
        }
    }

    /// The time. Hovering shows it can be edited; clicking turns it into a field.
    private func timeLabel(_ text: String) -> some View {
        Hoverable { hovered in
            let highlight = hovered && p.editable
            Text(text)
                // h:mm:ss needs a smaller size to fit inside the ticks.
                .font(.system(size: text.count > 5 ? 27 : 34, weight: .light))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: p.phase != .idle))
                .animation(.snappy, value: text)
                .opacity(p.paused ? 0.4 : 1)
                .padding(.horizontal, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(highlight ? Theme.fill : .clear))
                // A short underline, like an editable field.
                .overlay(alignment: .bottom) {
                    Capsule().fill(p.accent.opacity(highlight ? 0.7 : 0)).frame(width: highlight ? 28 : 0, height: 2).offset(y: 1)
                }
                .contentShape(Rectangle())
                .pointerStyle(p.editable ? .horizontalText : nil)
                .onTapGesture { if p.editable { beginEdit() } }
                .help(p.editable ? "Click to type a time" : "")
        }
    }

    private var timeField: some View {
        @Bindable var ui = ui
        return TextField("", text: $ui.timeDraft)
            .textFieldStyle(.plain)
            .font(.system(size: 34, weight: .light))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .frame(width: 96)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.accent.opacity(0.6), lineWidth: 1.5)))
            .focused($fieldFocused)
            .onSubmit(commit)
            .onExitCommand { ui.editingTime = false }
            .onChange(of: fieldFocused) { _, focused in if !focused && ui.editingTime { commit() } }
    }

    private func beginEdit() {
        ui.timeDraft = "\(p.phase == .idle ? workMinutes : Int((timer.remaining() / 60).rounded()))"
        ui.editingTime = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func commit() {
        defer { ui.editingTime = false }
        guard let minutes = Self.parseMinutes(ui.timeDraft) else { return }
        let clamped = min(Pref.maxWorkMinutes, max(1, minutes))
        if p.phase == .idle { workMinutes = clamped } else if p.phase == .work { timer.setRemaining(TimeInterval(clamped * 60)) }
    }

    /// "45", "45m", "1:30", "1h30", "1h 30m", "1.5h" → minutes.
    static func parseMinutes(_ raw: String) -> Int? {
        var s = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if let colon = s.firstIndex(of: ":") {
            guard let h = Int(s[..<colon]), let m = Int(s[s.index(after: colon)...]), m < 60 else { return nil }
            return h * 60 + m
        }
        func dropUnit(_ text: inout String) { if text.hasSuffix("min") { text.removeLast(3) } else if text.hasSuffix("m") { text.removeLast() } }
        if let h = s.firstIndex(of: "h") {
            guard let hours = Double(s[..<h]) else { return nil }
            var rest = String(s[s.index(after: h)...])
            dropUnit(&rest)
            guard let mins = rest.isEmpty ? 0 : Int(rest), mins >= 0 else { return nil }
            return Int((hours * 60).rounded()) + mins
        }
        dropUnit(&s)
        return Int(s)
    }
}

// MARK: Title

private struct TitleView: View {
    let p: Presentation
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if p.editable && ui.editingTitle { field } else { label }
            if p.phase == .work {
                if ui.confirmEnd {
                    Text("End this session early?").font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 22).transition(.opacity)
                } else {
                    BlockedSitesButton(style: .line)
                }
            } else if p.breakReady {
                Text(BreakTip.text(timer))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
    }

    private func titleText(size: CGFloat) -> some View {
        Text(p.title).font(.system(size: size, weight: .bold)).lineLimit(1)
    }

    /// The session name. Hovering shows it can be renamed and a click edits it.
    private var label: some View {
        Hoverable { hovered in
            let highlight = hovered && p.editable
            HStack(spacing: 6) {
                // Long task names step down a size, then truncate.
                ViewThatFits(in: .horizontal) {
                    titleText(size: 21)
                    titleText(size: 17)
                    titleText(size: 15).truncationMode(.tail)
                }
                .contentTransition(.opacity)
                if highlight {
                    Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).transition(.opacity)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(highlight ? Theme.fill : .clear))
            .padding(.horizontal, -6)
            .contentShape(Rectangle())
            .pointerStyle(p.editable ? .horizontalText : nil)
            .onTapGesture {
                guard p.editable else { return }
                ui.beginTitleEdit(timer)
                DispatchQueue.main.async { fieldFocused = true }
            }
            .help(p.editable ? "Click to rename this session" : p.title)
        }
    }

    private var field: some View {
        @Bindable var ui = ui
        let suggestions = ui.suggestions
        return TextField("What are you working on?", text: $ui.titleDraft)
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .bold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.fill)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(p.accent.opacity(0.6), lineWidth: 1.5)))
            .padding(.horizontal, -6)
            .focused($fieldFocused)
            .onSubmit {
                if let pick = suggestions[safe: ui.selected ?? -1] { ui.titleDraft = pick.title }
                ui.commitTitle(timer)
            }
            .onExitCommand { ui.editingTitle = false }
            .onChange(of: fieldFocused) { _, focused in if !focused && ui.editingTitle { ui.commitTitle(timer) } }
            .onChange(of: ui.titleDraft) { ui.selected = nil }
            .onKeyPress(.downArrow) { move(1, count: suggestions.count); return .handled }
            .onKeyPress(.upArrow) { move(-1, count: suggestions.count); return .handled }
            .onKeyPress(.tab) {
                // Tab fills in the highlighted (or first) suggestion without committing.
                guard let pick = suggestions[safe: ui.selected ?? 0] else { return .ignored }
                ui.titleDraft = pick.title
                return .handled
            }
            .overlay(alignment: .topLeading) {
                if !suggestions.isEmpty {
                    SuggestionsMenu(items: suggestions)
                        .offset(x: -6, y: 32)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
    }

    private func move(_ step: Int, count: Int) {
        guard count > 0 else { return }
        ui.selected = min(count - 1, max(0, (ui.selected ?? (step > 0 ? -1 : count)) + step))
    }
}

/// A small menu of recent names under the field, like a search field's completions.
private struct SuggestionsMenu: View {
    let items: [RecentTitle]
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recent")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 2)
            ForEach(Array(items.enumerated()), id: \.element.title) { index, item in
                Hoverable { hovered in
                    let selected = ui.selected == index || (ui.selected == nil && hovered)
                    Button {
                        ui.titleDraft = item.title
                        ui.commitTitle(timer)
                    } label: {
                        HStack(spacing: 8) {
                            Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 8)
                            Text(DailyStats.durationText(item.seconds))
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                        }
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(selected ? Color.accentColor : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(4)
        .frame(width: 222, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .tint(.blue)
    }
}

/// A pill during a break with something to do for a minute.
private struct BreakTip: View {
    let accent: Color
    @Environment(TimerModel.self) private var timer

    static func text(_ timer: TimerModel) -> String {
        let tips = ["Stand up and stretch.", "Look at something far away.", "Refill your water.", "Step outside for a minute.", "Close your eyes and breathe."]
        return tips[timer.stats.today.entries.count % tips.count]
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "cup.and.saucer.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
            Text(Self.text(timer)).lineLimit(1)
            Spacer(minLength: 6)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Capsule().fill(Theme.fill))
        .transition(.opacity)
    }
}

// MARK: Buttons

/// Start, which morphs into Pause/Resume (or Skip on a break), "+N min ▾" and End.
/// End asks first during a session, so a stray click doesn't cut it short.
private struct ActionsView: View {
    let p: Presentation
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    /// What "+N min" adds. Picking another amount from its menu changes the button.
    @AppStorage("addMinutes") private var addMinutes = 10
    @Namespace private var glass
    private static let addOptions = [5, 10, 15, 25]

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: p.phase == .work || p.breakReady ? 6 : 8) {
                if p.phase == .work && ui.confirmEnd {
                    GlassButton(height: 30, horizontalPadding: 14, glassID: "primary", namespace: glass, action: { ui.confirmEnd = false }) {
                        Text("Cancel").font(.system(size: 12.5, weight: .semibold))
                    }
                    .keyboardShortcut(.cancelAction)
                    GlassButton(prominent: true, height: 30, horizontalPadding: 14, glassID: "more", namespace: glass, action: { timer.stop() }) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            // "End & log 12m": says what ending now keeps.
                            let elapsed = timer.elapsed(at: context.date)
                            Label(elapsed < 60 ? "End session" : "End & log \(DailyStats.durationText(elapsed))", systemImage: "stop.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    // Pausing is the button you least want, so it's glass; red is for Start and Resume.
                    GlassButton(prominent: p.phase != .work || p.paused, tint: p.phase.isBreak || p.breakReady ? Theme.green : nil,
                                height: 30, horizontalPadding: p.phase == .work ? 12 : 14, glassID: "primary", namespace: glass, action: primary) {
                        Label(p.primaryTitle, systemImage: p.primarySymbol)
                            .font(.system(size: 12.5, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .keyboardShortcut(ui.editingText ? nil : p.phase == .idle ? .defaultAction : p.phase == .work ? KeyboardShortcut(.space, modifiers: []) : nil)
                    .help(p.primaryHelp)
                    // Paused, it's just Resume and End: adding time can wait until you're back.
                    if (p.phase == .work && !p.paused) || (timer.canContinueSession && !p.breakReady) {
                        addTimeButton.transition(.opacity)
                    }
                    if p.phase == .work {
                        endButton("End session  ⌘.") { ui.confirmEnd = true }
                    } else if p.phase.isBreak {
                        endButton("End the break  ⌘.") { timer.stop() }
                    }
                }
                if p.phase == .idle && !p.breakReady { BlockedSitesButton(style: .compact).transition(.opacity) }
            }
        }
    }

    private func primary() {
        // Starting while renaming uses the new name.
        if ui.editingTitle { ui.commitTitle(timer) }
        switch p.phase {
        case .idle: p.breakReady ? timer.startBreak() : timer.startWork()
        case .work: timer.togglePause()
        case .shortBreak, .longBreak: timer.skip()
        }
    }

    /// A quiet word-only button: clearly not another Pause.
    private func endButton(_ help: String, action: @escaping () -> Void) -> some View {
        Hoverable { hovered in
            Button(action: action) {
                Text("End")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hovered ? .primary : .secondary)
                    .padding(.horizontal, 3)
                    .frame(height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .pointerStyle(.link)
            .help(help)
        }
        .transition(.opacity)
    }

    /// "+10 min" adds time; the chevron offers other amounts, and the one you pick
    /// becomes what the button adds.
    private var addTimeButton: some View {
        HStack(spacing: 0) {
            Button { try? timer.addTime(addMinutes) } label: {
                Text("+\(addMinutes) min").padding(.leading, 11).padding(.trailing, 6).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help(p.phase == .work ? "Add \(addMinutes) minutes" : "Keep going for \(addMinutes) more minutes")
            .accessibilityLabel("Add \(addMinutes) minutes")
            Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 0.5, height: 14)
            Menu {
                Section("Add time") {
                    ForEach(Self.addOptions, id: \.self) { minutes in
                        Toggle("+\(minutes) min", isOn: Binding(get: { addMinutes == minutes }, set: { _ in addMinutes = minutes; try? timer.addTime(minutes) }))
                    }
                }
                if p.phase == .work {
                    Divider()
                    Button("Take 5 min off") { timer.adjust(minutes: -5) }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 21, height: 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More amounts")
            .accessibilityLabel("Other amounts of time")
        }
        .font(.system(size: 12.5, weight: .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: Capsule())
        .glassEffectID("more", in: glass)
        .pointerStyle(.link)
    }
}

/// "10 more minutes · Skip break", with a one-line hint of what each does on hover.
private struct BreakChoices: View {
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                link("10 more minutes", hint: "Carry on with this session, blocking on") { timer.continueSession(minutes: 10) }
                Text("·").foregroundStyle(.tertiary)
                link("Skip break", hint: "No break; back to ready") { timer.skipBreak() }
            }
            .font(.system(size: 12))
            Text(ui.choiceHint ?? " ").font(.system(size: 11)).foregroundStyle(.tertiary).opacity(ui.choiceHint == nil ? 0 : 1)
        }
        .padding(.top, -4)
        .animation(Theme.spring, value: ui.choiceHint)
    }

    private func link(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
        TextLink(title: title, underline: true, onHover: { inside in
            if inside { ui.choiceHint = hint } else if ui.choiceHint == hint { ui.choiceHint = nil }
        }, action: action)
    }
}

/// What's blocked, as logos and a count. Next to Start it's compact; during a
/// session it's a line under the title. The logos fan out on hover; a click opens the picker.
private struct BlockedSitesButton: View {
    enum Style { case compact, line }
    let style: Style
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        let blocker = SiteBlocker.shared, sites = blocker.blockedSites
        let live = blocker.settings.enabled && !sites.isEmpty && blocker.helperInstalled
        let needsSetup = blocker.settings.enabled && !sites.isEmpty && !blocker.helperInstalled
        let text = !blocker.settings.enabled ? (style == .line ? "Not blocking sites" : "Blocking off")
            : sites.isEmpty ? (style == .line ? "Choose sites to block" : "Block sites")
            : style == .line && needsSetup ? "Blocking needs setup" : "\(sites.count) blocked"
        Hoverable { hovered in
            Button { ui.blocklistShown.toggle() } label: {
                HStack(spacing: style == .line ? 7 : 6) {
                    if live {
                        SiteIconStack(domains: SiteIconStore.distinct(sites, limit: 4), size: style == .line ? 16 : 15, spread: hovered || ui.blocklistShown)
                    } else if style == .line {
                        Image(systemName: "shield.slash").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(needsSetup ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    } else {
                        Image(systemName: "shield.slash")
                    }
                    Text(text)
                    if style == .line {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                            .opacity(hovered ? 1 : 0).offset(x: hovered ? 0 : -3)
                    }
                }
                .modifier(BlockedStyle(style: style, hovered: hovered, needsSetup: needsSetup))
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Choose sites to block")
            .accessibilityLabel(text)
        }
        .popover(isPresented: $ui.blocklistShown, arrowEdge: .bottom) {
            // With "Lock blocked sites" on, the picker is locked until the running session ends.
            BlockPickerView(lockedUntil: Pref.lockBlocklist.bool && timer.phase == .work && live ? Date().addingTimeInterval(timer.remaining()) : nil)
        }
        .transition(.opacity)
    }
}

private struct BlockedStyle: ViewModifier {
    let style: BlockedSitesButton.Style
    let hovered: Bool, needsSetup: Bool

    func body(content: Content) -> some View {
        switch style {
        case .line:
            content.lineLimit(1).foregroundStyle(hovered ? .primary : .secondary)
                .font(.system(size: 12)).monospacedDigit().frame(height: 22).contentShape(Rectangle())
        case .compact:
            content
                // Sites are chosen but the one-time setup hasn't been done.
                .overlay(alignment: .topLeading) { if needsSetup { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 9, y: -1) } }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 4)
                .frame(height: 26)
                .background(Capsule().fill(hovered ? Theme.fill : .clear))
                .contentShape(Capsule())
        }
    }
}

/// Small and quiet in the corner until hovered.
private struct SettingsButton: View {
    @Environment(PopoverState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        Hoverable { hovered in
            Button { ui.quickSettingsShown.toggle() } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hovered || ui.quickSettingsShown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                    .rotationEffect(.degrees(hovered ? 45 : 0))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(hovered ? Theme.fill : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .pointerStyle(.link)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .popover(isPresented: $ui.quickSettingsShown, arrowEdge: .bottom) { QuickSettingsView() }
    }
}

/// Shortcuts for things that have no visible button.
private struct HiddenShortcuts: View {
    let p: Presentation
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui

    var body: some View {
        ZStack {
            Button("") { SettingsWindow.show() }.keyboardShortcut(",", modifiers: .command)
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            if p.phase != .idle && !ui.editingText {
                // Not while idle: these would swallow keystrokes in the task field.
                Button("") { timer.adjust(minutes: -5) }.keyboardShortcut("-", modifiers: [])
                Button("") { timer.adjust(minutes: 5) }.keyboardShortcut("=", modifiers: [])
                Button("") { timer.skip() }.keyboardShortcut(.rightArrow, modifiers: .command)
                // Skips the confirm: a shortcut is deliberate.
                Button("") { timer.stop() }.keyboardShortcut(".", modifiers: .command)
            }
            if p.phase.isBreak {
                Button("") { timer.togglePause() }.keyboardShortcut(.space, modifiers: [])
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
