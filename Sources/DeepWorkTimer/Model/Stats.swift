import Foundation
import Observation

/// One day's focus, saved in UserDefaults as JSON under "stats.yyyy-MM-dd".
struct DailyStats: Codable, Identifiable {
    struct Entry: Codable, Hashable {
        var intention: String
        var seconds: TimeInterval
        var endedAt: Date
        var completed: Bool
    }
    var day: String
    var sessions = 0
    var focusSeconds: TimeInterval = 0
    var entries: [Entry] = []
    /// What each of the day's sessions is for, by position: the first done session is 0.
    var notes: [SessionNote] = []
    var id: String { day }
    init(day: String, sessions: Int = 0, focusSeconds: TimeInterval = 0, entries: [Entry] = []) {
        (self.day, self.sessions, self.focusSeconds, self.entries) = (day, sessions, focusSeconds, entries)
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        focusSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .focusSeconds) ?? 0
        entries = try c.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        notes = try c.decodeIfPresent([SessionNote].self, forKey: .notes) ?? []
    }

    static let keyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func key(for date: Date) -> String { keyFormatter.string(from: date) }
    static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

/// A session's plan: a few points to get through, ticked off as they're done. Its name is the session's title.
struct SessionNote: Codable, Equatable {
    struct Point: Codable, Equatable, Hashable {
        var text: String
        var done = false
    }
    var title = ""
    var points: [Point] = []
}

/// Every day's stats, read once and kept in memory. Changes write only that day's key.
@MainActor @Observable
final class StatsStore {
    private(set) var days: [String: DailyStats]
    private(set) var todayKey = DailyStats.key(for: Date())
    private let persists: Bool  // a store made from given days (in tests) keeps changes in memory only
    init(days: [String: DailyStats]? = nil) {
        persists = days == nil
        self.days = days ?? UserDefaults.standard.dictionaryRepresentation().reduce(into: [:]) { out, item in
            guard item.key.hasPrefix("stats."), let data = item.value as? Data,
                  let stats = try? JSONDecoder().decode(DailyStats.self, from: data) else { return }
            out[stats.day] = stats
        }
    }
    var today: DailyStats { days[todayKey] ?? DailyStats(day: todayKey) }
    /// Returns true if the date moved on since the last call.
    @discardableResult
    func checkDay() -> Bool {
        let key = DailyStats.key(for: Date())
        guard key != todayKey else { return false }
        todayKey = key
        return true
    }

    func day(_ offset: Int) -> DailyStats {
        let key = DailyStats.key(for: Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date())
        return days[key] ?? DailyStats(day: key)
    }
    func record(_ entry: DailyStats.Entry) {
        update { $0.focusSeconds += entry.seconds; if entry.completed { $0.sessions += 1 }; $0.entries.append(entry) }
    }
    func note(at index: Int) -> SessionNote { today.notes[safe: index] ?? SessionNote() }
    func setNote(_ note: SessionNote, at index: Int) {
        guard index >= 0, note != self.note(at: index) else { return }
        update { while $0.notes.count <= index { $0.notes.append(SessionNote()) }; $0.notes[index] = note }
    }
    /// Makes room for a new session's note; the ones after it move down a place.
    func insertNote(at index: Int) {
        update { while $0.notes.count < index { $0.notes.append(SessionNote()) }; $0.notes.insert(SessionNote(), at: index) }
    }
    func removeNote(at index: Int) {
        guard today.notes.indices.contains(index) else { return }
        update { $0.notes.remove(at: index) }
    }
    /// Takes back today's last entry (a finished session that's being carried on).
    func removeLast(seconds: TimeInterval, completed: Bool) {
        guard !today.entries.isEmpty else { return }
        update {
            $0.entries.removeLast()
            $0.focusSeconds = max(0, $0.focusSeconds - seconds)
            if completed { $0.sessions = max(0, $0.sessions - 1) }
        }
    }

    private func update(_ change: (inout DailyStats) -> Void) {
        var stats = today
        change(&stats)
        days[stats.day] = stats
        if persists, let data = try? JSONEncoder().encode(stats) { UserDefaults.standard.set(data, forKey: "stats.\(stats.day)") }
    }

    /// Session names from the last `days` days, most recent first.
    func recentTitles(days: Int = 14) -> [RecentTitle] {
        var byTitle: [String: RecentTitle] = [:]
        for offset in 0..<days {
            for entry in day(offset).entries {
                let title = entry.intention.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                var item = byTitle[title.lowercased()] ?? RecentTitle(title: title, lastUsed: .distantPast)
                if entry.endedAt > item.lastUsed { item.lastUsed = entry.endedAt; item.title = title }
                byTitle[title.lowercased()] = item
            }
        }
        return byTitle.values.sorted { $0.lastUsed > $1.lastUsed }
    }
}

struct RecentTitle: Equatable {
    var title: String
    var lastUsed: Date
}

/// Today against the daily goal, one segment per session: done (at its real length), running, and still needed.
struct SessionPlan: Equatable {
    enum Kind: Equatable { case done(completed: Bool), current(progress: Double), next, planned }
    struct Segment: Equatable {
        var seconds: TimeInterval
        var kind: Kind
        var title = ""  // for done and running segments
        /// How far the running session is, "25m of 50m"; nothing for the others.
        var progressText: String {
            guard case .current(let progress) = kind else { return "" }
            return "\(DailyStats.durationText(seconds * progress)) of \(DailyStats.durationText(seconds))"
        }
    }
    var segments: [Segment]
    static let maxPlanned = 12  // keeps a long goal with short sessions readable
    init(done: [DailyStats.Entry], current: (length: TimeInterval, elapsed: TimeInterval, title: String)?,
         sessionLength: TimeInterval, goal: TimeInterval) {
        segments = done.map { Segment(seconds: $0.seconds, kind: .done(completed: $0.completed), title: $0.intention) }
        var used = done.reduce(0) { $0 + $1.seconds }
        if let current {
            segments.append(Segment(seconds: current.length, kind: .current(progress: min(1, current.elapsed / max(1, current.length))), title: current.title))
            used += current.length
        }
        var remaining = max(0, goal - used)
        guard remaining >= 60, sessionLength > 0 else { return }  // leftovers under a minute aren't worth a segment
        var length = sessionLength
        if (remaining / length).rounded(.up) > Double(Self.maxPlanned) { length = remaining / Double(Self.maxPlanned) }
        var first = current == nil
        while remaining >= 60 {
            let piece = min(length, remaining)
            segments.append(Segment(seconds: piece, kind: first ? .next : .planned))
            first = false
            remaining -= piece
        }
    }
    var doneCount: Int { segments.filter { if case .done = $0.kind { true } else { false } }.count }
}
