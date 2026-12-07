import SwiftUI

/// A line in today's sessions that takes the caret.
enum PlanLine: Hashable {
    case name(Int), point(Int, Int), newPoint(Int)
    var row: Int { switch self { case .name(let i), .point(let i, _), .newPoint(let i): i } }
}

/// Today's sessions, opened from the footer's dots: each name and its points are written in place, one click to type.
/// ↩ goes to a new point, ⌫ on an empty line removes it (on an empty name, the session), ⌘↩ adds a session, ↑ ↓ move.
struct DayPlanView: View {
    let plan: SessionPlan
    let goalMet: Bool
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @FocusState private var focus: PlanLine?
    /// The point being written under the focused session; it joins the list on ↩ or when the caret leaves.
    @Local private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.segments.indices, id: \.self) { row($0) }
            Hoverable { hovered in
                Button { addSession(after: plan.segments.count - 1) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").font(.system(size: 8, weight: .bold)).frame(width: 10, height: 10)
                        Text("Add a session").font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(hovered ? .secondary : .quaternary)
                    .padding(.leading, 14).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerStyle(.link)
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 10)
        .background { if !ui.editingText { shortcuts } }
        .onChange(of: focus) { old, new in
            ui.planFocused = new != nil
            left(old, for: new)
        }
        .onDisappear { left(focus, for: nil); ui.planFocused = false }
    }

    private func row(_ i: Int) -> some View {
        let kind = plan.segments[i].kind, done = Self.isDone(kind), points = timer.stats.note(at: i).points
        return Hoverable { hovered in
            HStack(alignment: .top, spacing: 12) {
                SessionDot(kind: kind, goalMet: goalMet).frame(width: 10, height: 10).scaleEffect(hovered ? 1.3 : 1).padding(.top, 5)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        // A finished session's name is its record; its points can still be ticked or written.
                        if done {
                            Text(timer.sessionName(at: i)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            if let entry = timer.stats.today.entries[safe: i] { took(entry, hovered: hovered) }
                        } else {
                            field(.name(i), "Session \(i + 1)", Binding(get: { timer.sessionName(at: i) }, set: { timer.setSessionName($0, at: i) }))
                                .font(.system(size: 13.5, weight: .semibold))
                            if hovered && timer.canRemoveSession(at: i) {
                                CircleButton(symbol: "xmark", label: "Remove this session", iconSize: 8.5, size: 20, weight: .bold, quiet: true) { remove(i) }
                                    .transition(.opacity)
                            }
                        }
                    }
                    .frame(height: 20)
                    ForEach(points.indices, id: \.self) { k in
                        HStack(spacing: 8) {
                            // The bullet ticks the point off.
                            Button { edit(i) { $0.points[k].done.toggle() } } label: { bullet(points[k].done) }
                                .buttonStyle(.plain).pointerStyle(.link).help(points[k].done ? "Not done yet" : "Done")
                            field(.point(i, k), "", Binding(get: { timer.stats.note(at: i).points[safe: k]?.text ?? "" },
                                                            set: { text in edit(i) { if $0.points.indices.contains(k) { $0.points[k].text = text } } }))
                                .font(.system(size: 12.5)).strikethrough(points[k].done, color: .secondary.opacity(0.5))
                                .foregroundStyle(points[k].done ? .tertiary : .secondary)
                        }
                    }
                    if focus?.row == i {
                        HStack(spacing: 8) {
                            bullet(false).opacity(0.5)
                            field(.newPoint(i), points.isEmpty ? "What will you get done?" : "Another point", $draft).font(.system(size: 12.5))
                        }
                        .transition(.opacity)
                    }
                }
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .onTapGesture { focus = done ? .newPoint(i) : .name(i) }
        }
    }

    /// A plain field that looks like the text it edits, with the keys that move between lines.
    private func field(_ line: PlanLine, _ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).lineLimit(1)
            .focused($focus, equals: line)
            .onSubmit { submit(line) }
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                addSession(after: line.row)
                return .handled
            }
            .onKeyPress(.upArrow) { step(line, -1); return .handled }
            .onKeyPress(.downArrow) { step(line, 1); return .handled }
            .onKeyPress(.delete) { text.wrappedValue.isEmpty && backspace(line) ? .handled : .ignored }
            .onExitCommand { focus = nil }
    }

    /// Once a session is done, how long it took; hovered, when it ran.
    private func took(_ entry: DailyStats.Entry, hovered: Bool) -> some View {
        let time = { (date: Date) in date.formatted(date: .omitted, time: .shortened) }
        return Text(hovered ? "\(time(entry.endedAt.addingTimeInterval(-entry.seconds)))–\(time(entry.endedAt))" : DailyStats.durationText(entry.seconds))
            .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.tertiary).contentTransition(.opacity)
    }

    private func bullet(_ done: Bool) -> some View {
        Circle().fill(done ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary)).frame(width: 5, height: 5).frame(width: 10, height: 20).contentShape(Rectangle())
    }

    /// With no line focused: ↓ and ↑ go to the first and last line, ⌘↩ adds a session.
    private var shortcuts: some View {
        ZStack {
            Button("") { focus = lines.first }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { focus = lines.last }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { addSession(after: plan.segments.count - 1) }.keyboardShortcut(.return, modifiers: .command)
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    // MARK: Editing

    static func isDone(_ kind: SessionPlan.Kind) -> Bool { if case .done = kind { true } else { false } }

    /// Every line in order, for ↑ and ↓: names still to come, points, and the new point under the focused session.
    private var lines: [PlanLine] {
        plan.segments.indices.flatMap { i in
            (Self.isDone(plan.segments[i].kind) ? [] : [PlanLine.name(i)])
                + timer.stats.note(at: i).points.indices.map { .point(i, $0) }
                + (focus?.row == i ? [.newPoint(i)] : [])
        }
    }

    private func step(_ line: PlanLine, _ by: Int) {
        guard let at = lines.firstIndex(of: line), let next = lines[safe: at + by] else { return }
        focus = next
    }

    private func submit(_ line: PlanLine) {
        if case .newPoint(let i) = line { commitDraft(i) } else { focus = .newPoint(line.row) }
    }

    /// ⌫ on an empty line: the caret moves up (an empty point goes with it); an empty name with nothing under it takes the session out.
    private func backspace(_ line: PlanLine) -> Bool {
        switch line {
        case .name(let i):
            guard timer.stats.note(at: i).points.isEmpty, timer.canRemoveSession(at: i) else { return false }
            remove(i)
        case .point, .newPoint:
            // Moving the caret up is enough: leaving an empty point removes it.
            let at = lines.firstIndex(of: line) ?? 0
            focus = at > 0 ? lines[at - 1] : nil
        }
        return true
    }

    /// The caret left a line: a written new point joins the list, an emptied point goes.
    private func left(_ old: PlanLine?, for new: PlanLine?) {
        switch old {
        case .newPoint(let i): commitDraft(i)
        case .point(let i, let k) where timer.stats.note(at: i).points[safe: k]?.text.trimmingCharacters(in: .whitespaces).isEmpty == true:
            edit(i) { $0.points.remove(at: k) }
            if case .point(i, let j)? = new, j > k { focus = .point(i, j - 1) }
        default: break
        }
    }

    private func commitDraft(_ i: Int) {
        let text = draft.trimmingCharacters(in: .whitespaces)
        draft = ""
        if !text.isEmpty { edit(i) { $0.points.append(.init(text: text)) } }
    }

    private func edit(_ i: Int, _ change: (inout SessionNote) -> Void) {
        var note = timer.stats.note(at: i)
        change(&note)
        timer.stats.setNote(note, at: i)
    }

    private func addSession(after i: Int) {
        let at = withAnimation(Theme.spring) { timer.addSession(after: i) }
        DispatchQueue.main.async { focus = .name(at) }  // its field exists from the next pass
    }

    private func remove(_ i: Int) {
        if focus?.row == i { focus = nil }
        withAnimation(Theme.spring) { timer.removeSession(at: i) }
    }
}
