import SwiftUI

/// Your focus history: one sentence on how it's going, a GitHub-style grid of
/// the last 26 weeks (shaded by progress toward the daily goal), and what you
/// actually worked on. Hovering a day swaps the list for that day's sessions.
struct HistoryView: View {
    nonisolated static let weeks = 26
    private let data: HistoryData
    /// Just the grid and a one-line caption, for small spaces like the settings menu.
    private let compact: Bool
    @AppStorage(.dailyGoalMinutes) private var goalMinutes: Int
    @Local private var hover: HistoryData.Cell?
    private let cell: CGFloat = 11, gap: CGFloat = 3, labelWidth: CGFloat = 26
    private static let detailRows = 4

    init(days: [String: DailyStats], compact: Bool = false, weeks: Int = HistoryView.weeks) {
        data = HistoryData(days: days, weeks: min(weeks, Self.weeks))
        self.compact = compact
    }

    @MainActor
    init(stats: StatsStore, compact: Bool = false, weeks: Int = HistoryView.weeks) {
        self.init(days: stats.days, compact: compact, weeks: weeks)
    }

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: 8) {
                grid
                HStack {
                    if let hover {
                        let seconds = data.days[hover.key]?.focusSeconds ?? 0
                        Text("\(hover.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(seconds >= 60 ? duration(seconds) : "no focus")")
                    } else {
                        Text("\(duration(data.week(0))) in the last 7 days")
                    }
                    Spacer()
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            .frame(width: gridWidth)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                insight
                VStack(alignment: .trailing, spacing: 8) {
                    grid
                    legend
                }
                Divider()
                detail
            }
            .padding(20)
            .frame(width: gridWidth + 40)
            .monospacedDigit()
        }
    }

    private var gridWidth: CGFloat { labelWidth + gap + CGFloat(data.columns.count) * (cell + gap) - gap }
    private func duration(_ seconds: TimeInterval) -> String { DailyStats.durationText(seconds) }
    private func bold(_ s: String) -> Text { Text(s).fontWeight(.semibold).foregroundStyle(.primary) }

    /// The single most interesting thing about your recent focus, as a sentence.
    private var insight: some View {
        let week = bold(duration(data.week(0)))
        return Group {
            switch data.insight {
            case .empty: Text("Your sessions will show up here.")
            case .keepStreak(let n): Text("Focus today to keep your \(bold("\(n)-day streak")).")
            case .bestWeekSince(let label): Text("\(week) in the last 7 days, your best week since \(label).")
            case .bestWeekYet: Text("\(week) in the last 7 days, your best week yet.")
            case .nearStreakRecord(let left, let best): Text("\(bold("\(left) more \(left == 1 ? "day" : "days")")) beats your longest streak of \(best).")
            case .versusLastWeek(let up, let percent): Text("\(week) in the last 7 days, \(up ? "up" : "down") \(percent)% on the week before.")
            case .plain: Text("\(week) in the last 7 days.")
            }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(.secondary)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Grid

    private var grid: some View {
        HStack(alignment: .top, spacing: gap) {
            VStack(alignment: .leading, spacing: gap) {
                Color.clear.frame(width: labelWidth, height: 12)
                ForEach(0..<7, id: \.self) { row in
                    // Every other weekday, in the calendar's own order.
                    let cal = Calendar.current
                    Text(row % 2 == 1 ? String(cal.shortWeekdaySymbols[(row + cal.firstWeekday - 1) % 7].prefix(3)) : "")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .frame(width: labelWidth, height: cell, alignment: .leading)
                }
            }
            ForEach(data.columns.indices, id: \.self) { i in
                VStack(spacing: gap) {
                    Text(data.monthLabel(i)).font(.system(size: 10)).foregroundStyle(.tertiary).fixedSize().frame(width: cell, height: 12, alignment: .leading)
                    ForEach(0..<7, id: \.self) { row in
                        if let day = data.columns[i][row] { square(day) } else { Color.clear.frame(width: cell, height: cell) }
                    }
                }
            }
        }
    }

    private func square(_ day: HistoryData.Cell) -> some View {
        let seconds = data.days[day.key]?.focusSeconds ?? 0
        let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        return shape
            .fill(color(for: seconds))
            .overlay(shape.strokeBorder(hover == day ? Color.primary.opacity(0.7) : (day.isToday ? Theme.red : .clear), lineWidth: 1.2))
            .frame(width: cell, height: cell)
            .onHover { inside in if inside { hover = day } else if hover == day { hover = nil } }
            .accessibilityLabel("\(day.date.formatted(date: .abbreviated, time: .omitted)): \(seconds >= 60 ? duration(seconds) : "no focus")")
    }

    /// Brightness tracks progress toward the daily goal, in four steps.
    private func color(for seconds: TimeInterval) -> Color {
        guard seconds >= 60 else { return Theme.track }
        let ratio = seconds / Double(max(1, goalMinutes * 60))
        return Theme.red.opacity(ratio < 0.25 ? 0.25 : ratio < 0.5 ? 0.45 : ratio < 1 ? 0.7 : 1)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("Less").padding(.trailing, 2)
            ForEach([0.0, 0.2, 0.4, 0.8, 1.2], id: \.self) { ratio in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(color(for: ratio * Double(goalMinutes * 60))).frame(width: 10, height: 10)
            }
            Text("More").padding(.leading, 2)
        }
        .font(.system(size: 10))
        .foregroundStyle(.tertiary)
    }

    // MARK: Detail

    /// What you worked on this week, or the hovered day's sessions.
    private var detail: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let hover {
                let stats = data.days[hover.key], total = stats?.focusSeconds ?? 0
                header(hover.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()), trailing: total >= 60 ? duration(total) : nil)
                let entries = (stats?.entries ?? []).sorted { $0.endedAt < $1.endedAt }
                if entries.isEmpty {
                    placeholder(total >= 60 ? "Session details weren't saved for this day." : "No focus sessions this day.")
                } else {
                    ForEach(Array(entries.prefix(Self.detailRows).enumerated()), id: \.offset) { sessionRow($0.element) }
                    if entries.count > Self.detailRows { more(entries.count - Self.detailRows) }
                }
            } else {
                header("This week", trailing: data.week(0) >= 60 ? duration(data.week(0)) : nil)
                if data.workedOn.isEmpty {
                    placeholder("No sessions in the last 7 days.")
                } else {
                    let top = data.workedOn.first?.seconds ?? 1
                    ForEach(data.workedOn.prefix(Self.detailRows), id: \.name) { topicRow($0.name, seconds: $0.seconds, fraction: $0.seconds / top) }
                    if data.workedOn.count > Self.detailRows { more(data.workedOn.count - Self.detailRows) }
                }
            }
        }
        // Keep the panel from jumping as you move across days.
        .frame(minHeight: 16 + CGFloat(Self.detailRows) * 26 + 14, alignment: .top)
    }

    private func header(_ title: String, trailing: String?) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .semibold))
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .frame(height: 16)
    }

    private func topicRow(_ name: String, seconds: TimeInterval, fraction: Double) -> some View {
        HStack(spacing: 12) {
            Text(name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule().fill(Theme.redGradient).frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(width: 110, height: 5)
            Text(duration(seconds)).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
        }
        .frame(height: 16)
    }

    private func sessionRow(_ entry: DailyStats.Entry) -> some View {
        HStack(spacing: 12) {
            Text(entry.endedAt.addingTimeInterval(-entry.seconds).formatted(date: .omitted, time: .shortened))
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
            Text(entry.intention.isEmpty ? "Untitled session" : entry.intention)
                .font(.system(size: 12.5))
                .foregroundStyle(entry.intention.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(duration(entry.seconds)).font(.system(size: 12)).foregroundStyle(.secondary)
            Image(systemName: entry.completed ? "checkmark.circle.fill" : "stop.circle")
                .font(.system(size: 11))
                .foregroundStyle(entry.completed ? AnyShapeStyle(Theme.red) : AnyShapeStyle(.tertiary))
                .help(entry.completed ? "Finished" : "Ended early")
        }
        .frame(height: 16)
    }

    private func placeholder(_ text: String) -> some View { Text(text).font(.system(size: 12)).foregroundStyle(.tertiary) }
    private func more(_ n: Int) -> some View { Text("+\(n) more").font(.system(size: 11)).foregroundStyle(.tertiary) }
}

/// Everything History shows, worked out once in single passes over the days.
struct HistoryData {
    struct Cell: Equatable { let date: Date, key: String, isToday: Bool }
    enum Insight {
        case empty, keepStreak(Int), bestWeekSince(String), bestWeekYet
        case nearStreakRecord(left: Int, best: Int), versusLastWeek(up: Bool, percent: Int), plain
    }

    let days: [String: DailyStats]
    /// Columns of 7 days, oldest first. The last ends today; days after today are nil.
    let columns: [[Cell?]]
    /// Focus per day, by how many days ago.
    private let focus: [TimeInterval]
    private(set) var insight = Insight.plain
    let workedOn: [(name: String, seconds: TimeInterval)]

    init(days: [String: DailyStats], weeks: Int) {
        self.days = days
        let cal = Calendar.current, now = Date(), today = cal.startOfDay(for: now), span = HistoryView.weeks * 7
        focus = (0..<span).map { days[DailyStats.key(for: cal.date(byAdding: .day, value: -$0, to: now) ?? now)]?.focusSeconds ?? 0 }

        let weekdayIndex = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -(weeks - 1) * 7 - weekdayIndex, to: today)!
        columns = (0..<weeks).map { w in
            (0..<7).map { d in
                let date = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                return date <= today ? Cell(date: date, key: DailyStats.key(for: date), isToday: date == today) : nil
            }
        }

        // Session names from the last 7 days, most time first; unnamed sessions are grouped.
        var totals: [String: (name: String, seconds: TimeInterval)] = [:]
        for offset in 0..<7 {
            let key = DailyStats.key(for: cal.date(byAdding: .day, value: -offset, to: now) ?? now)
            for entry in days[key]?.entries ?? [] {
                let trimmed = entry.intention.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = trimmed.isEmpty ? "Untitled sessions" : trimmed
                totals[name.lowercased(), default: (name, 0)].seconds += entry.seconds
            }
        }
        workedOn = totals.values.sorted { $0.seconds > $1.seconds }
        insight = findInsight(now: now)
    }

    /// Total for the 7 days ending `k` weeks ago (k = 0: the last 7 days).
    func week(_ k: Int) -> TimeInterval { focus[k * 7 ..< min(focus.count, k * 7 + 7)].reduce(0, +) }

    func monthLabel(_ i: Int) -> String {
        func month(_ i: Int) -> Int? { columns[i].compactMap { $0 }.first.map { Calendar.current.component(.month, from: $0.date) } }
        guard i < columns.count - 1, let first = columns[i].compactMap({ $0 }).first, let m = month(i) else { return "" }
        if i > 0, month(i - 1) == m { return "" }
        // No label squeezed into the first column when the month changes right after.
        if i == 0, month(1) != m { return "" }
        return first.date.formatted(.dateTime.month(.abbreviated))
    }

    private func findInsight(now: Date) -> Insight {
        guard focus.contains(where: { $0 >= 60 }) else { return .empty }
        // Days in a row with some focus, ending today (or yesterday, so an unstarted today doesn't break it).
        let streak = focus.dropFirst(focus[0] >= 60 ? 0 : 1).prefix { $0 >= 60 }.count
        if focus[0] < 60, streak >= 2 { return .keepStreak(streak) }

        let thisWeek = week(0), lastWeek = week(1)
        if thisWeek > lastWeek, thisWeek >= 3600 {
            // The most recent earlier week that matched or beat this one.
            if let k = (2..<HistoryView.weeks).first(where: { week($0) >= thisWeek }) {
                if k >= 4 { return .bestWeekSince((Calendar.current.date(byAdding: .day, value: -k * 7, to: now) ?? now).formatted(.dateTime.month(.wide))) }
            } else if (1..<HistoryView.weeks).filter({ week($0) > 0 }).count >= 3 {
                return .bestWeekYet
            }
        }

        let best = focus.reduce(into: (best: 0, run: 0)) { acc, seconds in
            acc.run = seconds >= 60 ? acc.run + 1 : 0
            acc.best = max(acc.best, acc.run)
        }.best
        if streak >= 3, best > streak, best - streak <= 3 { return .nearStreakRecord(left: best - streak + 1, best: best) }

        if lastWeek >= 3600 {
            let change = Int(((thisWeek - lastWeek) / lastWeek * 100).rounded())
            if abs(change) >= 10 { return .versusLastWeek(up: change > 0, percent: abs(change)) }
        }
        return .plain
    }
}

/// The full history in its own window, opened from the settings menu.
@MainActor
enum HistoryWindow {
    private static var window: NSWindow?

    static func show() {
        // Fresh data each time it's opened.
        let controller = NSHostingController(rootView: HistoryView(stats: TimerModel.live?.stats ?? StatsStore()))
        if let window { window.contentViewController = controller } else {
            let window = NSWindow(contentViewController: controller)
            window.title = "Focus History"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        MenuBarController.shared?.close()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
