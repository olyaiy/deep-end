import SwiftUI

/// Today's sessions, opened from the footer: each dot drops to its own row, under it the session's name and points.
struct DayPlanView: View {
    let plan: SessionPlan
    let dots: Namespace.ID
    var goalMet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.segments.indices, id: \.self) { i in
                PlanRow(index: i, segment: plan.segments[i], goalMet: goalMet, dots: dots)
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 10)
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

    private var done: Bool { if case .done = segment.kind { true } else { false } }
    private var editing: Bool { ui.editingSession == index }
    private var note: SessionNote { timer.stats.note(at: index) }
    /// The running and next sessions are named by the timer's title, so the popover and the list agree.
    private var source: PopoverState.NameSource {
        switch segment.kind {
        case .done: .fixed
        case .current, .next: .title
        case .planned: .note
        }
    }
    private var name: String {
        switch source {
        case .fixed: segment.title
        case .title: timer.intention
        case .note: note.title
        }
    }

    var body: some View {
        Hoverable { hovered in
            HStack(alignment: .top, spacing: 12) {
                SessionDot(kind: segment.kind, goalMet: goalMet).frame(width: 10, height: 10)
                    .matchedGeometryEffect(id: index, in: dots)
                    .scaleEffect(hovered && !editing ? 1.3 : 1).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    if editing { editor } else { summary(hovered: hovered) }
                }
                // The words follow the dot down rather than arriving with it.
                .opacity(appeared ? 1 : 0).offset(y: appeared ? 0 : -6)
            }
            .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovered && !editing && !done ? Theme.fill : .clear))
            .contentShape(Rectangle())
            .onTapGesture { if !editing && !done { begin() } }
        }
        .onAppear { withAnimation(Theme.spring.delay(0.12 + Double(index) * 0.04)) { appeared = true } }
    }

    private func summary(hovered: Bool) -> some View {
        Group {
            HStack(spacing: 8) {
                Text(name.isEmpty ? "Session \(index + 1)" : name)
                    .font(.system(size: 13.5, weight: name.isEmpty ? .medium : .semibold))
                    .foregroundStyle(name.isEmpty ? AnyShapeStyle(.tertiary) : done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if hovered && !done {
                    Text(note.points.isEmpty ? "Add points" : "Edit").font(.system(size: 12)).foregroundStyle(.secondary).transition(.opacity)
                }
            }
            .frame(height: 20)
            ForEach(Array(note.points.enumerated()), id: \.offset) { k, point in
                HStack(spacing: 9) {
                    // Clicking a point's bullet ticks it off.
                    Button { toggle(k) } label: {
                        Circle().fill(point.done ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary)).frame(width: 5, height: 5)
                            .frame(width: 14, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).pointerStyle(.link).help(point.done ? "Not done yet" : "Done")
                    Text(point.text).font(.system(size: 12.5)).strikethrough(point.done, color: .secondary.opacity(0.5))
                        .foregroundStyle(point.done ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary)).lineLimit(1)
                }
                .padding(.leading, -4)
            }
        }
    }

    @ViewBuilder private var editor: some View {
        @Bindable var ui = ui
        if source == .fixed {
            Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.secondary).frame(height: 20)
        } else {
            TextField("Session \(index + 1)", text: $ui.noteDraft.title).textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold)).frame(height: 20)
                .focused($focus, equals: .name).onSubmit { insertPoint(at: 0) }
        }
        ForEach(ui.noteDraft.points.indices, id: \.self) { k in
            HStack(spacing: 9) {
                Circle().fill(.tertiary).frame(width: 5, height: 5).frame(width: 14, height: 20)
                TextField(k == 0 ? "What will you get done?" : "", text: pointText(k)).textFieldStyle(.plain).font(.system(size: 12.5))
                    .focused($focus, equals: .point(k))
                    .onSubmit { insertPoint(at: k + 1) }
                    .onKeyPress(.delete) { removeIfEmpty(k) ? .handled : .ignored }
            }
            .padding(.leading, -4)
        }
        Text("↩ next point · esc done").font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.top, 3)
            .onAppear { focus = ui.noteDraft.title.isEmpty && source != .fixed ? .name : .point(ui.noteDraft.points.count - 1) }
            .onExitCommand { ui.commitNote(timer) }
    }

    private func begin() { ui.beginNote(index, name: name, source: source, timer: timer) }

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

    private func insertPoint(at k: Int) {
        ui.noteDraft.points.insert(.init(text: ""), at: min(k, ui.noteDraft.points.count))
        focus = .point(k)
    }

    /// Backspace in an empty point removes it and goes back to the line above.
    private func removeIfEmpty(_ k: Int) -> Bool {
        guard ui.noteDraft.points[safe: k]?.text.isEmpty == true else { return false }
        if ui.noteDraft.points.count > 1 {
            ui.noteDraft.points.remove(at: k)
            focus = k > 0 ? .point(k - 1) : .name
        } else {
            focus = .name
        }
        return true
    }
}
