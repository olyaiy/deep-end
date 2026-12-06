import SwiftUI

/// Today's sessions, opened from the footer: each dot drops to its own row, under it the session's name and points.
/// ↑ ↓ pick a row, ↩ writes in it, ⌫ takes a planned one out, ⌘↩ adds one after it.
struct DayPlanView: View {
    let plan: SessionPlan
    let dots: Namespace.ID
    var goalMet = false
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.segments.indices, id: \.self) { i in
                PlanRow(index: i, segment: plan.segments[i], goalMet: goalMet, dots: dots)
            }
            addRow
        }
        .padding(.horizontal, 8).padding(.bottom, 10)
        .background { if !ui.editingText { keys } }
    }

    /// Another session at the end, one more onto today's goal. Quiet until hovered.
    private var addRow: some View {
        Hoverable { hovered in
            Button { PlanRow.addSession(after: plan.segments.count - 1, timer: timer, ui: ui) } label: {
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

    private var keys: some View {
        ZStack {
            Button("") { move(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { move(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { PlanRow.addSession(after: ui.selectedSession ?? plan.segments.count - 1, timer: timer, ui: ui) }
                .keyboardShortcut(.return, modifiers: .command)
            if let i = ui.selectedSession, let segment = plan.segments[safe: i] {
                Button("") { if !PlanRow.isDone(segment.kind) { ui.beginNote(i, kind: segment.kind, timer: timer) } }
                    .keyboardShortcut(.return, modifiers: [])
                Button("") { PlanRow.remove(i, timer: timer, ui: ui) }.keyboardShortcut(.delete, modifiers: [])
                Button("") { ui.selectedSession = nil }.keyboardShortcut(.cancelAction)
            }
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func move(_ step: Int) {
        let last = plan.segments.count - 1
        guard last >= 0 else { return }
        withAnimation(Theme.spring) { ui.selectedSession = min(last, max(0, (ui.selectedSession ?? (step > 0 ? -1 : last + 1)) + step)) }
    }
}

private struct PlanRow: View {
    let index: Int
    let segment: SessionPlan.Segment
    let goalMet: Bool
    let dots: Namespace.ID
    @Environment(TimerModel.self) private var timer
    @Environment(PopoverState.self) private var ui
    @Local private var appeared = false
    @FocusState private var focus: Field?
    enum Field: Hashable { case name, point(Int) }

    static func isDone(_ kind: SessionPlan.Kind) -> Bool { if case .done = kind { true } else { false } }
    private var done: Bool { Self.isDone(segment.kind) }
    private var editing: Bool { ui.editingSession == index }
    private var selected: Bool { ui.selectedSession == index }
    private var note: SessionNote { timer.stats.note(at: index) }
    private var name: String { timer.sessionName(at: index) }
    private var placeholder: String { "Session \(index + 1)" }

    var body: some View {
        Hoverable { hovered in
            HStack(alignment: .top, spacing: 12) {
                SessionDot(kind: segment.kind, goalMet: goalMet).frame(width: 10, height: 10)
                    .matchedGeometryEffect(id: index, in: dots)
                    .scaleEffect((hovered || selected) && !editing ? 1.3 : 1).padding(.top, 5)
                VStack(alignment: .leading, spacing: 0) {
                    if editing { editor } else { summary(hovered: hovered) }
                }
                // The words follow the dot down rather than arriving with it.
                .opacity(appeared ? 1 : 0).offset(y: appeared ? 0 : -6)
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { write(caret: nil) }
            .animation(Theme.spring, value: editing)
        }
        .onAppear { withAnimation(Theme.spring.delay(0.12 + Double(min(index, 8)) * 0.04)) { appeared = true } }
    }

    private func summary(hovered: Bool) -> some View {
        Group {
            HStack(spacing: 6) {
                Text(name.isEmpty ? placeholder : name)
                    .font(.system(size: 13.5, weight: name.isEmpty ? .medium : .semibold))
                    .foregroundStyle(name.isEmpty ? AnyShapeStyle((hovered || selected) && !done ? .secondary : .tertiary)
                                     : done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .overlay(alignment: .bottom) {
                        // The row ↑ ↓ are on: a short red underline, not a box.
                        if selected { Capsule().fill(Theme.red).frame(height: 1.5).offset(y: 3).transition(.opacity) }
                    }
                Spacer(minLength: 8)
                if done, let entry = timer.stats.today.entries[safe: index] { took(entry, hovered: hovered) }
                if hovered && !done {
                    if timer.canRemoveSession(at: index) {
                        CircleButton(symbol: "xmark", label: "Remove this session", iconSize: 8.5, size: 20, weight: .bold, quiet: true) {
                            Self.remove(index, timer: timer, ui: ui)
                        }
                        .help("Remove this session  ⌫").transition(.opacity)
                    }
                }
            }
            .frame(height: 20)
            ForEach(Array(note.points.enumerated()), id: \.offset) { k, point in
                HStack(spacing: 8) {
                    // Clicking a point's bullet ticks it off.
                    Button { toggle(k) } label: { bullet(done: point.done).contentShape(Rectangle()) }
                        .buttonStyle(.plain).pointerStyle(.link).help(point.done ? "Not done yet" : "Done")
                    Text(point.text).font(.system(size: 12.5)).strikethrough(point.done, color: .secondary.opacity(0.5))
                        .foregroundStyle(point.done ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .onTapGesture { write(caret: k) }
                }
            }
        }
    }

    /// Once a session is done, how long it took; hovered, when it ran.
    private func took(_ entry: DailyStats.Entry, hovered: Bool) -> some View {
        let start = entry.endedAt.addingTimeInterval(-entry.seconds)
        return Group {
            if hovered {
                Text("\(start.formatted(date: .omitted, time: .shortened))–\(entry.endedAt.formatted(date: .omitted, time: .shortened))")
            } else {
                Text(DailyStats.durationText(entry.seconds))
            }
        }
        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.tertiary).contentTransition(.opacity)
    }

    private func bullet(done: Bool = false) -> some View {
        Circle().fill(done ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary)).frame(width: 5, height: 5).frame(width: 10, height: 20)
    }

    private var editor: some View {
        @Bindable var ui = ui
        return VStack(alignment: .leading, spacing: 0) {
            if ui.noteNameSource == .fixed {
                Text(name.isEmpty ? placeholder : name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.secondary).frame(height: 20)
            } else {
                TextField(placeholder, text: $ui.noteDraft.title).textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold)).frame(height: 20)
                    .focused($focus, equals: .name)
                    .onSubmit { goToPoint(0) }
                    .onKeyPress(.return, phases: .down) { $0.modifiers.contains(.command) ? newSession() : .ignored }
                    .onKeyPress(.downArrow) { goToPoint(0); return .handled }
                    .onKeyPress(.delete) { removeIfBlank() }
            }
            ForEach(ui.noteDraft.points.indices, id: \.self) { k in
                HStack(spacing: 8) {
                    bullet()
                    TextField(k == 0 ? "What will you get done?" : "", text: pointText(k)).textFieldStyle(.plain).font(.system(size: 12.5))
                        .focused($focus, equals: .point(k))
                        .onSubmit { insertPoint(at: k + 1) }
                        .onKeyPress(.return, phases: .down) { $0.modifiers.contains(.command) ? newSession() : .ignored }
                        .onKeyPress(.upArrow) { focus = k > 0 ? .point(k - 1) : (ui.noteNameSource == .fixed ? focus : .name); return .handled }
                        .onKeyPress(.downArrow) { if k + 1 < ui.noteDraft.points.count { focus = .point(k + 1) }; return .handled }
                        .onKeyPress(.delete) { removeIfEmpty(k) ? .handled : .ignored }
                }
            }
        }
        .onAppear {
            let target: Field = if let k = ui.noteCaret { .point(k) } else if ui.noteNameSource == .fixed { .point(0) } else { .name }
            // The fields exist only after this pass, so the caret is placed on the next one.
            DispatchQueue.main.async { focus = target }
        }
        .onExitCommand { ui.commitNote(timer) }
    }

    // MARK: Actions

    private func write(caret: Int?) {
        guard !editing else { return }
        if done && caret == nil { return }  // a finished session's name is its record; its points can still be ticked or edited
        ui.beginNote(index, kind: segment.kind, timer: timer, caret: caret)
    }

    static func addSession(after index: Int, timer: TimerModel, ui: PopoverState) {
        ui.commitNote(timer)
        let at = withAnimation(Theme.spring) { timer.addSession(after: index) }
        ui.beginNote(at, kind: .planned, timer: timer)
    }

    static func remove(_ index: Int, timer: TimerModel, ui: PopoverState) {
        guard timer.canRemoveSession(at: index) else { return }
        if ui.editingSession == index { ui.editingSession = nil } else { ui.commitNote(timer) }
        withAnimation(Theme.spring) {
            timer.removeSession(at: index)
            ui.selectedSession = max(0, index - 1)
        }
    }

    private func newSession() -> KeyPress.Result {
        Self.addSession(after: index, timer: timer, ui: ui)
        return .handled
    }

    private func toggle(_ k: Int) {
        var changed = note
        guard changed.points.indices.contains(k) else { return }
        changed.points[k].done.toggle()
        timer.stats.setNote(changed, at: index)
    }

    /// Reads and writes by position, so a point removed while its field is on screen can't crash it.
    private func pointText(_ k: Int) -> Binding<String> {
        Binding(get: { ui.noteDraft.points[safe: k]?.text ?? "" },
                set: { if ui.noteDraft.points.indices.contains(k) { ui.noteDraft.points[k].text = $0 } })
    }

    /// From the name, ↩ goes to the first point, making it only if there isn't an empty one waiting.
    private func goToPoint(_ k: Int) {
        if ui.noteDraft.points.isEmpty { ui.noteDraft.points = [.init(text: "")] }
        focus = .point(min(k, ui.noteDraft.points.count - 1))
    }

    private func insertPoint(at k: Int) {
        // ↩ on an empty last point would only stack blank lines.
        if k == ui.noteDraft.points.count, ui.noteDraft.points.last?.text.trimmingCharacters(in: .whitespaces).isEmpty == true { return }
        ui.noteDraft.points.insert(.init(text: ""), at: min(k, ui.noteDraft.points.count))
        focus = .point(k)
    }

    /// ⌫ in an empty point removes it and goes back up a line.
    private func removeIfEmpty(_ k: Int) -> Bool {
        guard ui.noteDraft.points[safe: k]?.text.isEmpty == true else { return false }
        if ui.noteDraft.points.count > 1 { ui.noteDraft.points.remove(at: k) }
        focus = k > 0 ? .point(k - 1) : (ui.noteNameSource == .fixed ? focus : .name)
        return true
    }

    /// ⌫ in an empty name with nothing written takes the session out.
    private func removeIfBlank() -> KeyPress.Result {
        let blank = ui.noteDraft.title.isEmpty && ui.noteDraft.points.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard blank, timer.canRemoveSession(at: index) else { return .ignored }
        Self.remove(index, timer: timer, ui: ui)
        return .handled
    }
}
