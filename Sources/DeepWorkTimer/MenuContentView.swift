import SwiftUI

/// The menu bar popover: the dial on the left, three rows on the right
/// (title, task or status, buttons). Every state keeps the same three rows so
/// Start turns into Pause in place without the layout jumping.
struct MenuContentView: View {
    @EnvironmentObject private var timer: TimerModel
    @AppStorage(Prefs.Key.workMinutes) private var workMinutes = 50
    @AppStorage(Prefs.Key.dailyGoalMinutes) private var goalMinutes = 240
    @AppStorage(Prefs.Key.effectsEnabled) private var effectsEnabled = true
    @AppStorage(Prefs.Key.musicEnabled) private var musicEnabled = true
    @ObservedObject private var blocker = SiteBlocker.shared
    @StateObject private var blocklist = Flag()
    @StateObject private var quickSettings = Flag()
    @StateObject private var historyShown = Flag()
    /// The session dot under the pointer, if any.
    @StateObject private var hoveredDot: HoveredSegment
    /// The pointer is somewhere over the footer.
    @StateObject private var footerHovered = Flag()
    /// The pointer is on the row of dots (or its − / +).
    @StateObject private var dotsHovered: Flag
    /// What the hovered "10 more minutes" / "Skip break" link does.
    @StateObject private var choiceHint = HintText()
    @StateObject private var timeEdit = TimeEditState()
    /// "End" was clicked: the buttons ask to confirm before the session is cut short.
    @StateObject private var confirmEnd = Flag()
    /// What "+N min" adds. Picking another amount from its menu changes the button.
    @AppStorage("addMinutes") private var addMinutes = 10
    @AppStorage(Prefs.Key.lockBlocklist) private var lockBlocklist = false
    /// The Today row is showing the current track instead (while you hover the music).
    @StateObject private var musicRow: Flag
    @ObservedObject private var music = MusicController.shared
    @FocusState private var timeFieldFocused: Bool
    /// Renaming the running session.
    @StateObject private var titleEdit: TimeEditState
    @FocusState private var titleFieldFocused: Bool
    /// Typing in a field: single-key shortcuts (Space, =, -) must not fire.
    private var editingText: Bool { timeEdit.editing || titleEdit.editing }
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var glass

    private var phase: Phase { timer.phase }
    private var isBreak: Bool { phase == .shortBreak || phase == .longBreak }
    /// A session just finished and its break is waiting to be started.
    private var breakReady: Bool { phase == .idle && timer.pendingBreak != nil }
    private var accent: Color { isBreak || breakReady ? Theme.green : Theme.red }
    private static let dialSize: CGFloat = 148
    /// Minutes around the whole dial.
    private static let dialMinutes = Double(Prefs.maxWorkMinutes)

    /// `musicExpanded` opens with the track row showing (for design previews).
    /// `editingTitle` opens with the name being edited and `recents` suggested (for design previews).
    init(musicExpanded: Bool = false, hoveringDot: Int? = nil, hoveringGoal: Bool = false, editingTitle: String? = nil, recents: [RecentTitle] = []) {
        let row = Flag()
        row.value = musicExpanded
        _musicRow = StateObject(wrappedValue: row)
        let dot = HoveredSegment()
        dot.index = hoveringDot
        _hoveredDot = StateObject(wrappedValue: dot)
        let edit = TimeEditState()
        if let editingTitle {
            edit.editing = true
            edit.draft = editingTitle
            edit.recents = recents
        }
        _titleEdit = StateObject(wrappedValue: edit)
        let goal = Flag()
        goal.value = hoveringGoal
        _dotsHovered = StateObject(wrappedValue: goal)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                dial
                    .frame(width: Self.dialSize, height: Self.dialSize)
                VStack(alignment: .leading, spacing: phase == .work ? 16 : 12) {
                    titleBlock
                        .zIndex(1)
                    middleRow
                    actions
                    if breakReady { breakChoices }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.top, 20)
            .padding(.bottom, 16)
            Divider().opacity(0.6)
            footer
        }
        .frame(width: 420)
        // The menu bar window is translucent; in light mode a dark wallpaper (like
        // the focus one) shows through as murky grey. A mostly-white layer keeps
        // contrast crisp while letting a hint of the desktop through.
        .background(colorScheme == .light ? Color.white.opacity(0.86) : .clear)
        .overlay(alignment: .topTrailing) { settingsButton.padding(8) }
        .tint(Theme.red)
        .animation(Theme.morph, value: phase)
        .animation(Theme.morph, value: timer.isPaused)
        .animation(Theme.morph, value: confirmEnd.value)
        .onChange(of: phase) { confirmEnd.value = false }
        .background { hiddenShortcuts }
        // A click anywhere that isn't a control ends editing (and keeps what was typed).
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if titleEdit.editing { titleFieldFocused = false; commitTitleEdit() }
                    if timeEdit.editing { timeFieldFocused = false }
                }
        )
        .onChange(of: music.isVisible) { _, open in
            if !open && titleEdit.editing { commitTitleEdit() }
        }
        .contextMenu {
            Button("Settings…") { SettingsWindow.show() }
            Divider()
            Button("Quit Deep End") { NSApp.terminate(nil) }
        }
    }

    // MARK: Dial

    private var dial: some View {
        ZStack {
            // While running, the knob only shows on hover so the dial doesn't look like a slider.
            TimerRing(fraction: dialFraction, tint: accent, onDrag: dialDrag, dragThreshold: phase == .idle ? 0 : 4,
                      knobOnHover: phase == .work)
                .opacity(timer.isPaused ? 0.5 : 1)
                .animation(.interactiveSpring, value: workMinutes)

            VStack(spacing: 4) {
                if timeEdit.editing {
                    timeField
                } else {
                    timeLabel
                }
                Text(timeEdit.editing ? "Minutes · ↩" : dialCaption)
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .tracking(0.3)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: dialCaption)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: phase) { timeEdit.editing = false; titleEdit.editing = false }
    }

    private var timeEditable: Bool { (phase == .idle && !breakReady) || phase == .work }

    /// The time. Hovering shows it can be edited; clicking turns it into a field.
    private var timeLabel: some View {
        Hoverable { hovered in
            let highlight = hovered && timeEditable
            Text(timeText)
                // h:mm:ss needs a smaller size to fit inside the ticks.
                .font(.system(size: timeText.count > 5 ? 27 : 34, weight: .light))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: phase != .idle))
                .animation(.snappy, value: timeText)
                .opacity(timer.isPaused ? 0.4 : 1)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(highlight ? Theme.fill : .clear)
                )
                .overlay(alignment: .bottom) {
                    // A short underline, like an editable field.
                    Capsule()
                        .fill(accent.opacity(highlight ? 0.7 : 0))
                        .frame(width: highlight ? 28 : 0, height: 2)
                        .offset(y: 1)
                }
                .contentShape(Rectangle())
                .pointerStyle(timeEditable ? .horizontalText : nil)
                .onTapGesture { if timeEditable { beginTimeEdit() } }
                .help(timeEditable ? "Click to type a time" : "")
        }
    }

    private var timeField: some View {
        TextField("", text: $timeEdit.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 34, weight: .light))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .frame(width: 96)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.fill)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(accent.opacity(0.6), lineWidth: 1.5))
            )
            .focused($timeFieldFocused)
            .onSubmit(commitTimeEdit)
            .onExitCommand { timeEdit.editing = false }
            .onChange(of: timeFieldFocused) { _, focused in
                if !focused && timeEdit.editing { commitTimeEdit() }
            }
    }

    private func beginTimeEdit() {
        let minutes = phase == .idle ? workMinutes : Int((timer.remaining / 60).rounded())
        timeEdit.draft = "\(minutes)"
        timeEdit.editing = true
        DispatchQueue.main.async { timeFieldFocused = true }
    }

    private func commitTimeEdit() {
        defer { timeEdit.editing = false }
        guard let minutes = Self.parseMinutes(timeEdit.draft) else { return }
        let clamped = min(Prefs.maxWorkMinutes, max(1, minutes))
        switch phase {
        case .idle: workMinutes = clamped
        case .work: timer.setRemaining(TimeInterval(clamped * 60))
        case .shortBreak, .longBreak: break
        }
    }

    /// "45", "45m", "1:30", "1h30", "1h 30m", "1.5h" → minutes.
    static func parseMinutes(_ raw: String) -> Int? {
        let s = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if s.isEmpty { return nil }
        if let colon = s.firstIndex(of: ":") {
            guard let h = Int(s[..<colon]), let m = Int(s[s.index(after: colon)...]), m < 60 else { return nil }
            return h * 60 + m
        }
        if let h = s.firstIndex(of: "h") {
            guard let hours = Double(s[..<h]) else { return nil }
            var rest = String(s[s.index(after: h)...])
            if rest.hasSuffix("min") { rest.removeLast(3) } else if rest.hasSuffix("m") { rest.removeLast() }
            let mins = rest.isEmpty ? 0 : (Int(rest) ?? -1)
            guard mins >= 0 else { return nil }
            return Int((hours * 60).rounded()) + mins
        }
        var digits = s
        if digits.hasSuffix("min") { digits.removeLast(3) } else if digits.hasSuffix("m") { digits.removeLast() }
        return Int(digits)
    }

    /// Focus time is shown on a fixed 120-minute face, like a kitchen timer, so
    /// the dial you set is the dial that drains. Breaks fill the whole face.
    private var dialFraction: Double {
        switch phase {
        case .idle: breakReady ? 1 : Double(workMinutes) / Self.dialMinutes
        case .work: timer.remaining / (Self.dialMinutes * 60)
        case .shortBreak, .longBreak: 1 - timer.progress
        }
    }

    private var dialDrag: ((Double) -> Void)? {
        switch phase {
        case .idle: breakReady ? nil : setDuration
        case .work: setRemaining
        case .shortBreak, .longBreak: nil
        }
    }

    private var timeText: String {
        if breakReady { return TimerModel.format(TimeInterval(timer.pendingBreakMinutes() * 60)) }
        return phase == .idle ? TimerModel.format(TimeInterval(workMinutes * 60)) : timer.displayTime
    }

    /// Under the time: when it ends. Before a session, when it would end if you started now.
    private var dialCaption: String {
        switch phase {
        case .idle:
            if breakReady { return "Break" }
            let end = Date().addingTimeInterval(TimeInterval(workMinutes * 60))
            return "Ends at \(end.formatted(date: .omitted, time: .shortened))"
        case .work: return timer.isPaused ? "Paused" : "Ends at \(endTime)"
        case .shortBreak, .longBreak: return timer.isPaused ? "Paused" : "Back at \(endTime)"
        }
    }

    /// Minutes for a dial position, without wrapping past 12 o'clock.
    private func minutes(at fraction: Double, current: Int, step: Int) -> Int {
        let max = Prefs.maxWorkMinutes
        var minutes = Int((fraction * Self.dialMinutes / Double(step)).rounded()) * step
        if current >= max - 20 && minutes <= 20 { minutes = max }
        if current <= 20 && minutes >= max - 20 { minutes = step }
        return min(max, Swift.max(step, minutes))
    }

    private func setDuration(_ fraction: Double) {
        let new = minutes(at: fraction, current: workMinutes, step: 5)
        guard new != workMinutes else { return }
        workMinutes = new
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func setRemaining(_ fraction: Double) {
        let current = Int((timer.remaining / 60).rounded())
        let new = minutes(at: fraction, current: current, step: 1)
        guard new != current else { return }
        timer.setRemaining(TimeInterval(new * 60))
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Rows

    private func titleText(size: CGFloat) -> some View {
        Text(title)
            .font(.system(size: size, weight: .bold))
            .lineLimit(1)
    }

    /// The session name. Mid-session, hovering shows it can be renamed and a click edits it.
    /// Before a session and during one, the title is the session's name and a click renames it.
    private var titleEditable: Bool { phase == .work || (phase == .idle && !breakReady) }

    private var titleLabel: some View {
        Hoverable { hovered in
            let editable = titleEditable
            let highlight = hovered && editable
            HStack(spacing: 6) {
                // Long task names step down a size, then truncate. (minimumScaleFactor
                // shrank even short names here, because of the height it was offered.)
                ViewThatFits(in: .horizontal) {
                    titleText(size: 21)
                    titleText(size: 17)
                    titleText(size: 15).truncationMode(.tail)
                }
                .contentTransition(.opacity)
                if highlight {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(highlight ? Theme.fill : .clear)
            )
            .padding(.horizontal, -6)
            .contentShape(Rectangle())
            .pointerStyle(editable ? .horizontalText : nil)
            .onTapGesture { if editable { beginTitleEdit() } }
            .help(editable ? "Click to rename this session" : title)
        }
    }

    private var titleField: some View {
        TextField("What are you working on?", text: $titleEdit.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .bold))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.fill)
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent.opacity(0.6), lineWidth: 1.5))
            )
            .padding(.horizontal, -6)
            .focused($titleFieldFocused)
            .onSubmit {
                if let pick = suggestionList.indices.contains(titleEdit.selected ?? -1) ? suggestionList[titleEdit.selected!] : nil {
                    titleEdit.draft = pick.title
                }
                commitTitleEdit()
            }
            .onExitCommand { titleEdit.editing = false }
            .onChange(of: titleFieldFocused) { _, focused in
                if !focused && titleEdit.editing { commitTitleEdit() }
            }
            .onChange(of: titleEdit.draft) { titleEdit.selected = nil }
            .onKeyPress(.downArrow) { moveSuggestion(1); return .handled }
            .onKeyPress(.upArrow) { moveSuggestion(-1); return .handled }
            .onKeyPress(.tab) {
                // Tab fills in the highlighted (or first) suggestion without committing.
                guard let pick = suggestionList[safe: titleEdit.selected ?? 0] else { return .ignored }
                titleEdit.draft = pick.title
                return .handled
            }
            .overlay(alignment: .topLeading) {
                if !suggestionList.isEmpty {
                    suggestionsMenu
                        .offset(x: -6, y: 32)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
    }

    /// Recent session names matching what's typed, most recent first.
    private var suggestionList: [RecentTitle] {
        let draft = titleEdit.draft.trimmingCharacters(in: .whitespaces)
        return titleEdit.recents
            .filter { $0.title.caseInsensitiveCompare(draft) != .orderedSame }
            .filter { draft.isEmpty || $0.title.localizedCaseInsensitiveContains(draft) }
            .prefix(3)
            .map { $0 }
    }

    private func moveSuggestion(_ step: Int) {
        let count = suggestionList.count
        guard count > 0 else { return }
        let next = (titleEdit.selected ?? (step > 0 ? -1 : count)) + step
        titleEdit.selected = min(count - 1, max(0, next))
    }

    /// A small menu of recent names under the field, like a search field's completions.
    private var suggestionsMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recent")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 2)
            ForEach(Array(suggestionList.enumerated()), id: \.element.title) { index, item in
                Hoverable { hovered in
                    let selected = titleEdit.selected == index || (titleEdit.selected == nil && hovered)
                    Button {
                        titleEdit.draft = item.title
                        commitTitleEdit()
                    } label: {
                        HStack(spacing: 8) {
                            Text(item.title)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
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

    private func beginTitleEdit() {
        titleEdit.draft = timer.intention
        titleEdit.recents = RecentTitle.load()
        titleEdit.selected = nil
        titleEdit.editing = true
        DispatchQueue.main.async { titleFieldFocused = true }
    }

    private func commitTitleEdit() {
        defer { titleEdit.editing = false }
        timer.intention = titleEdit.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            if titleEditable && titleEdit.editing {
                titleField
            } else {
                titleLabel
            }
            if phase == .work {
                if confirmEnd.value {
                    Text("End this session early?")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(height: 22)
                        .transition(.opacity)
                } else {
                    blockedLine
                }
            } else if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
    }

    private var title: String {
        switch phase {
        case .idle: breakReady ? (timer.pendingBreak == .longBreak ? "Long break time" : "Break time")
            : (timer.intention.isEmpty ? "Deep Work" : timer.intention)
        case .work: timer.intention.isEmpty ? "Deep Work" : timer.intention
        case .shortBreak: "Break"
        case .longBreak: "Long Break"
        }
    }

    /// Today's total lives in the footer and the end time in the dial, so this is
    /// only for the moment a session finishes. (A running session shows `blockedLine`.)
    private var subtitle: String? {
        switch phase {
        case .idle: breakReady ? breakTip : nil
        case .work, .shortBreak, .longBreak: nil
        }
    }

    private var endTime: String {
        Date().addingTimeInterval(timer.remaining).formatted(date: .omitted, time: .shortened)
    }

    /// A status pill during a break; nothing otherwise (the title and the line under it say the rest).
    @ViewBuilder
    private var middleRow: some View {
        switch phase {
        case .idle where breakReady:
            // The tip is the subtitle now; the choices sit under the button.
            EmptyView()
        case .idle:
            // The title is the session's name (click it to rename), so no separate field.
            EmptyView()
        case .work:
            // What's blocked sits under the title now; the buttons move up.
            EmptyView()
        case .shortBreak, .longBreak:
            statusPill(symbol: "cup.and.saucer.fill", text: breakTip, trailing: nil)
        }
    }

    private func statusPill(symbol: String, text: String, trailing: String?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
            Text(text)
                .lineLimit(1)
            Spacer(minLength: 6)
            if let trailing {
                Text(trailing)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Capsule().fill(Theme.fill))
        .transition(.opacity)
    }

    // MARK: Today

    private static let goalOptions = [60, 120, 180, 240, 300, 360, 480]

    /// Today, told mostly by shape: the date (click for history), a dot per
    /// session against the goal, the time so far (click to change the goal), and
    /// the music. Nothing is boxed; hover swaps words in place.
    private var footer: some View {
        let goal = TimeInterval(goalMinutes * 60)
        let goalMet = timer.today.focusSeconds >= goal
        return HStack(spacing: 12) {
            dateButton
            goalDots(goalMet: goalMet)
            // Pointing at a dot puts that session where the time is; pointing at the row
            // shows the goal. With nothing done yet, "0m" stays hidden until you point at the footer.
            if let i = hoveredDot.index, i < sessionPlan.segments.count {
                dotDetail(SessionDots.describe(sessionPlan.segments[i], index: i))
                    // Clear of the + that shows beside the last dot while the row is hovered.
                    .padding(.leading, dotsHovered.value ? 8 : 0)
                    .transition(.opacity)
            } else if dotsHovered.value {
                Text(goalSessions == 1 ? "Goal 1 session" : "Goal \(goalSessions) sessions")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .padding(.leading, 8)
                    .transition(.opacity)
            } else if timer.today.focusSeconds >= 60 || goalMet || footerHovered.value {
                todayTime(goal: goal, goalMet: goalMet)
                    .transition(.opacity)
            }
            Spacer(minLength: 8)
            if musicEnabled { MusicStrip(compact: hoveredDot.index != nil || dotsHovered.value) }
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(height: 44)
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(Theme.spring) { footerHovered.value = inside } }
        .animation(Theme.spring, value: hoveredDot.index)
    }

    /// Today's goal as a number of sessions at your focus length.
    private var goalSessions: Int { max(1, Int((Double(goalMinutes) / Double(max(1, workMinutes))).rounded())) }

    private func setGoal(sessions: Int) {
        let n = min(12, max(1, sessions))
        goalMinutes = n * max(1, workMinutes)
    }

    /// The dots, with − and + either side while you point at them to change today's goal.
    /// They sit in the gaps beside the row, so nothing moves when they appear.
    private func goalDots(goalMet: Bool) -> some View {
        SessionDots(plan: sessionPlan, goalMet: goalMet, hover: hoveredDot)
            .animation(Theme.spring, value: sessionPlan)
            // The hover area reaches into the gaps either side, where − and + appear,
            // so moving onto them doesn't make them vanish. The negative padding keeps
            // the row's layout the same size.
            .padding(.vertical, 8)
            .padding(.horizontal, 22)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                if dotsHovered.value {
                    goalButton("minus", label: "One session less", enabled: goalSessions > 1) { setGoal(sessions: goalSessions - 1) }
                        .offset(x: 2)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .trailing) {
                if dotsHovered.value {
                    goalButton("plus", label: "One session more", enabled: goalSessions < 12) { setGoal(sessions: goalSessions + 1) }
                        .offset(x: -2)
                        .transition(.opacity)
                }
            }
            .onHover { inside in withAnimation(Theme.spring) { dotsHovered.value = inside } }
            .padding(.horizontal, -22)
            // Room for − between the date and the first dot.
            .padding(.leading, 8)
    }

    private func goalButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Hoverable { hovered in
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(hovered && enabled ? .primary : .secondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(hovered && enabled ? Theme.fill : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .pointerStyle(enabled ? .link : nil)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
            .help(label)
            .accessibilityLabel(label)
        }
    }

    private func dotDetail(_ info: (name: String, detail: String)) -> some View {
        HStack(spacing: 5) {
            Text(info.name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .truncationMode(.tail)
            // The length always shows; a long name gives way first.
            Text(info.detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .monospacedDigit()
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: 200, alignment: .leading)
    }

    /// The date like a tear-off calendar page. Hovering turns the month into
    /// "History ›", which is what a click opens.
    private var dateButton: some View {
        Hoverable { hovered in
            let open = hovered || historyShown.value
            Button { historyShown.value.toggle() } label: {
                HStack(spacing: 6) {
                    Text(Date(), format: .dateTime.day())
                        .font(.system(size: 20, weight: .light))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Date(), format: .dateTime.weekday(.abbreviated))
                            .font(.system(size: 9, weight: .heavy))
                            .textCase(.uppercase)
                            .tracking(0.4)
                            .foregroundStyle(Theme.red)
                        // The month gives way to "History ›" on hover; the row eases over to fit it.
                        Group {
                            if open {
                                Text("History ›")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Theme.redLight)
                            } else {
                                Text(Date(), format: .dateTime.month(.abbreviated))
                                    .font(.system(size: 9, weight: .semibold))
                                    .textCase(.uppercase)
                                    .tracking(0.4)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .fixedSize()
                        .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Your focus history")
            .accessibilityLabel("Today. Open your focus history")
        }
        .popover(isPresented: $historyShown.value, arrowEdge: .top) { HistoryView() }
    }

    /// Time so far. Hovering adds "of 4h"; clicking sets the daily goal.
    private func todayTime(goal: TimeInterval, goalMet: Bool) -> some View {
        Hoverable { hovered in
            Menu {
                Section("Daily goal") {
                    ForEach(Self.goalOptions, id: \.self) { minutes in
                        Toggle(DailyStats.durationText(TimeInterval(minutes * 60)), isOn: Binding(
                            get: { goalMinutes == minutes },
                            set: { if $0 { goalMinutes = minutes } }
                        ))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(DailyStats.durationText(timer.today.focusSeconds))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(goalMet ? AnyShapeStyle(Theme.green) : AnyShapeStyle(.primary))
                    if goalMet {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.green)
                            .symbolEffect(.bounce, value: goalMet)
                    }
                    if hovered {
                        Text("of \(DailyStats.durationText(goal))")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .transition(.opacity)
                    }
                }
                .monospacedDigit()
                .fixedSize()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .pointerStyle(.link)
            .fixedSize()
            .help("Set your daily goal")
        }
    }

    private var sessionPlan: SessionPlan {
        let done = timer.today.entries.map { SessionPlan.Done(seconds: $0.seconds, completed: $0.completed, title: $0.intention) }
        let current = phase == .work
            ? (length: timer.phaseDuration, elapsed: max(0, timer.phaseDuration - timer.remaining), title: timer.intention)
            : nil
        return SessionPlan(done: done, current: current,
                           sessionLength: TimeInterval(workMinutes * 60), goal: TimeInterval(goalMinutes * 60))
    }


    // MARK: Settings

    /// Small and quiet in the corner until hovered.
    private var settingsButton: some View {
        Hoverable { hovered in
            Button { quickSettings.value.toggle() } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hovered || quickSettings.value ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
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
        .popover(isPresented: $quickSettings.value, arrowEdge: .bottom) { QuickSettingsView() }
    }

    // MARK: Blocking

    private var blockedCount: Int { blocker.blockedSites.count }
    private var blockingLive: Bool { blocker.settings.enabled && blockedCount > 0 && blocker.helperInstalled }

    /// Next to Start: what will be blocked. Opens the picker.
    private var blockButton: some View {
        Hoverable { hovered in
            Button { blocklist.value.toggle() } label: {
                HStack(spacing: 6) {
                    if blockingLive {
                        SiteIconStack(domains: SiteIconStore.distinct(blocker.blockedSites, limit: 4), size: 15, spread: hovered || blocklist.value)
                    } else {
                        Image(systemName: "shield.slash")
                    }
                    Text(blockShortText)
                }
                    .overlay(alignment: .topLeading) {
                        // Sites are chosen but the one-time setup hasn't been done.
                        if blocker.settings.enabled && blockedCount > 0 && !blocker.helperInstalled {
                            Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 9, y: -1)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .padding(.horizontal, 4)
                    .frame(height: 26)
                    .background(Capsule().fill(hovered ? Theme.fill : .clear))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Choose sites to block")
        }
        .popover(isPresented: $blocklist.value, arrowEdge: .bottom) { BlockPickerView(lockedUntil: pickerLockedUntil) }
    }

    private var blockShortText: String {
        if !blocker.settings.enabled { return "Blocking off" }
        if blockedCount == 0 { return "Block sites" }
        return "\(blockedCount) blocked"
    }

    /// During a session, under the title: logos of what's blocked and how many.
    /// The logos fan out on hover to show it opens the picker.
    private var blockedLine: some View {
        Hoverable { hovered in
            Button { blocklist.value.toggle() } label: {
                HStack(spacing: 7) {
                    if blockingLive {
                        SiteIconStack(domains: SiteIconStore.distinct(blocker.blockedSites, limit: 4), spread: hovered || blocklist.value)
                    } else {
                        Image(systemName: "shield.slash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(blocker.settings.enabled && blockedCount > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                    Text(blockedLineText)
                        .lineLimit(1)
                        .foregroundStyle(hovered ? .primary : .secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .opacity(hovered ? 1 : 0)
                        .offset(x: hovered ? 0 : -3)
                }
                .font(.system(size: 12))
                .monospacedDigit()
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Choose sites to block")
            .accessibilityLabel(blockedLineText)
        }
        .popover(isPresented: $blocklist.value, arrowEdge: .bottom) { BlockPickerView(lockedUntil: pickerLockedUntil) }
        .transition(.opacity)
    }

    /// With "Lock blocked sites" on, the picker is locked until the running session ends.
    private var pickerLockedUntil: Date? {
        lockBlocklist && phase == .work && blockingLive ? Date().addingTimeInterval(timer.remaining) : nil
    }

    private var blockedLineText: String {
        if !blocker.settings.enabled { return "Not blocking sites" }
        if blockedCount == 0 { return "Choose sites to block" }
        if !blocker.helperInstalled { return "Blocking needs setup" }
        return "\(blockedCount) blocked"
    }

    private var breakTip: String {
        let tips = [
            "Stand up and stretch.",
            "Look at something far away.",
            "Refill your water.",
            "Step outside for a minute.",
            "Close your eyes and breathe.",
        ]
        return tips[timer.today.entries.count % tips.count]
    }

    /// Start, which morphs into Pause/Resume (or Skip on a break), "+N min ▾" and End.
    /// End asks first during a session, so a stray click doesn't cut it short.
    private var actions: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: phase == .work || breakReady ? 6 : 8) {
                if phase == .work && confirmEnd.value {
                    GlassButton(height: 30, horizontalPadding: 14, glassID: "primary", namespace: glass,
                                action: { confirmEnd.value = false }) {
                        Text("Cancel").font(.system(size: 12.5, weight: .semibold))
                    }
                    .keyboardShortcut(.cancelAction)
                    GlassButton(prominent: true, height: 30, horizontalPadding: 14, glassID: "more", namespace: glass,
                                action: { timer.stop() }) {
                        Label(endConfirmTitle, systemImage: "stop.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    // Pausing is the button you least want, so it's glass; red is for Start and Resume.
                    GlassButton(prominent: phase != .work || timer.isPaused, tint: isBreak || breakReady ? Theme.green : nil,
                                height: 30, horizontalPadding: phase == .work ? 12 : 14, glassID: "primary", namespace: glass, action: primaryAction) {
                        Label(primaryTitle, systemImage: primarySymbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    }
                    .keyboardShortcut(editingText ? nil : phase == .idle ? .defaultAction : phase == .work ? KeyboardShortcut(.space, modifiers: []) : nil)
                    .help(primaryHelp)

                    // Paused, it's just Resume and End: adding time can wait until you're back.
                    if (phase == .work && !timer.isPaused) || (timer.canContinueSession && !breakReady) {
                        addTimeButton.transition(.opacity)
                    }

                    if phase == .work {
                        textButton("End", help: "End session  ⌘.") { confirmEnd.value = true }
                    } else if isBreak {
                        textButton("End", help: "End the break  ⌘.") { timer.stop() }
                    }
                }

                if phase == .idle && !breakReady {
                    blockButton
                        .transition(.opacity)
                }
            }
        }
    }

    /// "10 more minutes · Skip break", with a one-line hint of what each does on hover.
    private var breakChoices: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                choiceLink("10 more minutes", hint: "Carry on with this session, blocking on") {
                    timer.continueSession(minutes: 10)
                }
                Text("·").foregroundStyle(.tertiary)
                choiceLink("Skip break", hint: "No break; back to ready") { timer.skipBreak() }
            }
            .font(.system(size: 12))
            Text(choiceHint.text ?? " ")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .opacity(choiceHint.text == nil ? 0 : 1)
        }
        .padding(.top, -4)
        .animation(Theme.spring, value: choiceHint.text)
    }

    private func choiceLink(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
        Hoverable { hovered in
            Button(action: action) {
                Text(title)
                    .foregroundStyle(hovered ? .primary : .secondary)
                    .underline(hovered, color: .secondary.opacity(0.6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onChange(of: hovered) { _, inside in
                if inside { choiceHint.text = hint } else if choiceHint.text == hint { choiceHint.text = nil }
            }
        }
    }

    private var primaryTitle: String {
        switch phase {
        case .idle: breakReady ? "Start break" : "Start"
        case .work: timer.isPaused ? "Resume" : "Pause"
        case .shortBreak, .longBreak: "Skip"
        }
    }

    private var primarySymbol: String {
        switch phase {
        case .idle: breakReady ? "cup.and.saucer.fill" : "play.fill"
        case .work: timer.isPaused ? "play.fill" : "pause.fill"
        case .shortBreak, .longBreak: "forward.end.fill"
        }
    }

    private var primaryHelp: String {
        switch phase {
        case .idle: breakReady ? "Start your break  ↩" : "Start  ↩"
        case .work: "Pause or resume  Space"
        case .shortBreak, .longBreak: "Skip the rest of this break"
        }
    }

    private static let addOptions = [5, 10, 15, 25]

    /// "+10 min" adds time; the chevron offers other amounts, and the one you
    /// pick becomes what the button adds.
    private var addTimeButton: some View {
        HStack(spacing: 0) {
            Button { addTime(addMinutes) } label: {
                Text("+\(addMinutes) min")
                    .padding(.leading, 11)
                    .padding(.trailing, 6)
                    .frame(height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .help(phase == .work ? "Add \(addMinutes) minutes" : "Keep going for \(addMinutes) more minutes")
            .accessibilityLabel("Add \(addMinutes) minutes")

            Rectangle()
                .fill(Color.primary.opacity(0.15))
                .frame(width: 0.5, height: 14)

            Menu {
                Section("Add time") {
                    ForEach(Self.addOptions, id: \.self) { minutes in
                        Toggle("+\(minutes) min", isOn: Binding(
                            get: { addMinutes == minutes },
                            set: { _ in addMinutes = minutes; addTime(minutes) }
                        ))
                    }
                }
                if phase == .work {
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

    private func addTime(_ minutes: Int) {
        phase == .work ? timer.adjust(minutes: minutes) : timer.continueSession(minutes: minutes)
    }

    /// A quiet word-only button (End, Skip): clearly not another Pause.
    private func textButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Hoverable { hovered in
            Button(action: action) {
                Text(title)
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

    /// "End & log 12m": says what ending now keeps.
    private var endConfirmTitle: String {
        let elapsed = max(0, timer.phaseDuration - timer.remaining)
        return elapsed < 60 ? "End session" : "End & log \(DailyStats.durationText(elapsed))"
    }

    private func primaryAction() {
        // Starting while renaming uses the new name.
        if titleEdit.editing { commitTitleEdit() }
        switch phase {
        case .idle: breakReady ? timer.startBreak() : timer.startWork()
        case .work: timer.togglePause()
        case .shortBreak, .longBreak: timer.skip()
        }
    }

    // MARK: Keyboard

    /// Shortcuts for things that no longer have a visible button.
    private var hiddenShortcuts: some View {
        ZStack {
            Button("") { SettingsWindow.show() }.keyboardShortcut(",", modifiers: .command)
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            if phase != .idle && !editingText {
                // Not while idle: these would swallow keystrokes in the task field.
                Button("") { timer.adjust(minutes: -5) }.keyboardShortcut("-", modifiers: [])
                Button("") { timer.adjust(minutes: 5) }.keyboardShortcut("=", modifiers: [])
                Button("") { timer.skip() }.keyboardShortcut(.rightArrow, modifiers: .command)
                // Skips the confirm: a shortcut is deliberate.
                Button("") { timer.stop() }.keyboardShortcut(".", modifiers: .command)
            }
            if isBreak {
                Button("") { timer.togglePause() }.keyboardShortcut(.space, modifiers: [])
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A session name used recently, with how long you've spent on it in the last two weeks.
struct RecentTitle: Equatable {
    var title: String
    var seconds: TimeInterval
    var lastUsed: Date

    static func load(days: Int = 14) -> [RecentTitle] {
        var byTitle: [String: RecentTitle] = [:]
        for offset in 0..<days {
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
            for entry in DailyStats.load(day: DailyStats.keyFormatter.string(from: date)).entries {
                let title = entry.intention.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let key = title.lowercased()
                var item = byTitle[key] ?? RecentTitle(title: title, seconds: 0, lastUsed: .distantPast)
                item.seconds += entry.seconds
                if entry.endedAt > item.lastUsed { item.lastUsed = entry.endedAt; item.title = title }
                byTitle[key] = item
            }
        }
        return byTitle.values.sorted { $0.lastUsed > $1.lastUsed }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

final class TimeEditState: ObservableObject {
    @Published var editing = false
    @Published var draft = ""
    /// Recent names to suggest while renaming, and the one picked with the arrow keys.
    @Published var recents: [RecentTitle] = []
    @Published var selected: Int?
}

final class HintText: ObservableObject {
    @Published var text: String?
}
