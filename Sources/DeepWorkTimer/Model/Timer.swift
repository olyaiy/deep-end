import AppKit
import Observation

enum Phase: String, Codable {
    case idle, work, shortBreak, longBreak
    var isBreak: Bool { self == .shortBreak || self == .longBreak }
    var agentName: String { [.idle: "idle", .work: "focus", .shortBreak: "short_break", .longBreak: "long_break"][self]! }
}

struct ToolError: Error { let message: String; init(_ m: String) { message = m } }

/// Carries a session into a new process (update or crash). JSON under "timer.snapshot": keys must stay readable by old and new builds.
struct TimerState: Codable, Equatable {
    /// The session that just ended, so "+10" can carry it on as one longer session.
    struct Finished: Codable, Equatable {
        var elapsed: TimeInterval
        var startedAt: Date?
        var cycleBefore: Int
        var recorded: Bool
        var completed: Bool
        var day: String
    }
    var phase = Phase.idle
    var endDate: Date?  // an end date, not ticks, so it survives sleep and restarts without drifting
    var pausedRemaining: TimeInterval?
    var phaseDuration: TimeInterval = 1
    var cycleCount = 0  // completed work sessions since the last long break
    var pendingBreak: Phase?  // earned but not started: breaks wait for you
    var workStartedAt: Date?
    var pendingBreakSince: Date?  // unclaimed, the offer lapses once the break would have been over
    var lastFinished: Finished?
}

@MainActor @Observable
final class TimerModel {
    static weak var live: TimerModel?
    private(set) var state = TimerState() { didSet { if state != oldValue { stateChanged() } } }
    var intention = UserDefaults.standard.string(forKey: "lastIntention") ?? "" {
        didSet {
            intentionSetAt = Date()
            if isLive { UserDefaults.standard.set(intention, forKey: "lastIntention"); UserDefaults.standard.set(intentionSetAt, forKey: "lastIntentionAt") }
        }
    }
    @ObservationIgnored private var intentionSetAt = UserDefaults.standard.object(forKey: "lastIntentionAt") as? Date ?? .distantPast
    let stats: StatsStore
    /// Called when a phase ends on its own (the popover opens to say so).
    @ObservationIgnored var onPhaseEnded: (() -> Void)?
    /// Test models never touch the real Focus, wallpaper or saved state.
    @ObservationIgnored private let isLive: Bool
    @ObservationIgnored private var deadline: Timer?
    @ObservationIgnored private var persistScheduled = false
    @ObservationIgnored private var dayObserver: Any?
    init(state: TimerState = TimerState(), stats: StatsStore? = nil, live: Bool = true) {
        self.state = state
        self.stats = stats ?? StatsStore()
        isLive = live
        guard live else { return }
        TimerModel.live = self
        forgetStaleTitle()
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TimerModel.live?.dayChanged() }
        }
    }

    // MARK: Reading
    var phase: Phase { state.phase }
    var isPaused: Bool { state.pausedRemaining != nil }
    var pendingBreak: Phase? { state.pendingBreak }
    var phaseDuration: TimeInterval { state.phaseDuration }
    var breakReady: Bool { phase == .idle && pendingBreak != nil }
    /// "+10" once a session has ended: it carries on (blocking and all) as one longer session.
    var canContinueSession: Bool { phase == .idle && state.lastFinished != nil }
    var sessionNumber: Int { min(state.cycleCount + 1, Pref.longBreakEvery) }  // 1-based, within the cycle
    func remaining(at now: Date = Date()) -> TimeInterval {
        if let paused = state.pausedRemaining { return paused }
        return max(0, (state.endDate ?? now).timeIntervalSince(now))
    }
    func progress(at now: Date = Date()) -> Double { phase == .idle ? 0 : min(1, max(0, 1 - remaining(at: now) / state.phaseDuration)) }
    func elapsed(at now: Date = Date()) -> TimeInterval { max(0, state.phaseDuration - remaining(at: now)) }
    func pendingBreakMinutes(_ kind: Phase? = nil) -> Int {
        (kind ?? pendingBreak) == .longBreak ? Pref.longBreakMinutes.int : Pref.shortBreakMinutes.int
    }
    static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded(.up))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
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

    // MARK: Commands (shared by the popover, deepwork:// links and agents)
    /// Ends a running break first, resumes a paused session. Throws if one is running.
    func start(minutes: Int? = nil, title: String? = nil) throws {
        if let title { intention = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if phase == .work {
            guard isPaused else { throw ToolError("A focus session is already running. Use add_time, set_time_remaining or end_session.") }
            return resume()
        }
        if phase.isBreak { stop() }
        startWork(minutes: minutes.map { min(Pref.maxWorkMinutes, max(1, $0)) })
    }

    // MARK: Today's plan (the popover's list; the next session's name is the title)
    /// The running session, or the next one if none is running: the first not yet done.
    var nextSessionIndex: Int { stats.today.entries.count }
    func sessionName(at index: Int) -> String {
        if index < nextSessionIndex { return stats.today.entries[index].intention }
        return index == nextSessionIndex ? intention : stats.note(at: index).title
    }
    /// Renames a session: a finished one's record, the running or next one's title, or one still to come.
    func setSessionName(_ name: String, at index: Int) {
        if index < nextSessionIndex { stats.renameEntry(at: index, to: name) } else if index == nextSessionIndex { intention = name } else {
            var note = stats.note(at: index)
            note.title = name
            stats.setNote(note, at: index)
        }
    }
    /// Can be taken out of the plan: a session still to come, not one that's done or running.
    func canRemoveSession(at index: Int) -> Bool { index > nextSessionIndex || (index == nextSessionIndex && phase != .work) }

    /// Adds an empty session after `index` (never ahead of the running or next one), one session onto today's goal.
    @discardableResult
    func addSession(after index: Int) -> Int {
        let at = max(index + 1, nextSessionIndex + 1), work = Pref.workMinutes.int
        stats.insertNote(at: at)
        Pref.dailyGoalMinutes.set(min(720, Pref.dailyGoalMinutes.int + work))
        return at
    }

    /// Takes a session out of today's plan and one session off the goal; the one after it moves up.
    func removeSession(at index: Int) {
        guard canRemoveSession(at: index) else { return }
        if index == nextSessionIndex { intention = stats.note(at: index + 1).title }
        stats.removeNote(at: index)
        let work = Pref.workMinutes.int
        Pref.dailyGoalMinutes.set(max(work, Pref.dailyGoalMinutes.int - work))
    }

    /// Negative takes time off. Right after a session ends, adding carries it on.
    func addTime(_ minutes: Int) throws {
        if canContinueSession && minutes > 0 { return continueSession(minutes: minutes) }
        try requireRunning()
        adjust(minutes: minutes)
    }
    func requireRunning() throws { guard phase != .idle else { throw ToolError("Nothing is running.") } }
    func startWork(minutes: Int? = nil) {
        if let minutes { Pref.workMinutes.set(minutes) }
        state.workStartedAt = Date()
        setPendingBreak(nil)
        begin(.work, minutes: Pref.workMinutes.int)
        if isLive { SessionEffects.apply() }
    }

    func pause() {
        guard !isPaused, state.endDate != nil else { return }
        state.pausedRemaining = remaining()
        state.endDate = nil
    }
    func resume() {
        guard let paused = state.pausedRemaining else { return }
        state.endDate = Date().addingTimeInterval(paused)
        state.pausedRemaining = nil
    }
    func togglePause() { isPaused ? resume() : pause() }
    /// Never drops below one minute left.
    func adjust(minutes: Int) { adjust(by: TimeInterval(minutes * 60)) }
    /// Total length, keeping the time already spent.
    func setPhaseLength(minutes: Int) { adjust(by: TimeInterval(minutes * 60) - state.phaseDuration) }
    func setRemaining(_ seconds: TimeInterval) { adjust(by: seconds - remaining()) }
    private func adjust(by delta: TimeInterval) {
        guard phase != .idle else { return }
        let newRemaining = max(60, remaining() + delta)
        let applied = newRemaining - remaining()
        if isPaused { state.pausedRemaining = newRemaining } else { state.endDate = Date().addingTimeInterval(newRemaining) }
        state.phaseDuration = max(60, state.phaseDuration + applied)
    }

    /// Skipping out of focus means you asked for the break: start it now.
    func skip() {
        finishPhase(completed: false)
        startBreak()
    }
    func continueSession(minutes: Int = 10) {
        guard phase == .idle, let last = state.lastFinished else { return }
        if last.recorded, last.day == stats.todayKey { stats.removeLast(seconds: last.elapsed, completed: last.completed) }
        let extra = TimeInterval(minutes * 60)
        var s = state
        s.cycleCount = last.cycleBefore
        s.pendingBreak = nil
        s.pendingBreakSince = nil
        s.lastFinished = nil
        s.workStartedAt = last.startedAt ?? Date()
        s.phase = .work
        s.phaseDuration = last.elapsed + extra
        s.endDate = Date().addingTimeInterval(extra)
        s.pausedRemaining = nil
        state = s
        if isLive { SessionEffects.apply(continuing: true) }
    }

    func startBreak() {
        guard let next = pendingBreak else { return }
        setPendingBreak(nil)
        begin(next, minutes: pendingBreakMinutes(next))
    }
    func skipBreak() { setPendingBreak(nil) }
    func stop() {
        if phase == .work {
            record(completed: false)
            if isLive { SessionEffects.revert() }
        }
        setPendingBreak(nil)
        reset()
    }

    // MARK: Internals
    private func setPendingBreak(_ next: Phase?) {
        if next == nil {
            state.pendingBreakSince = nil
            state.lastFinished = nil
        } else if state.pendingBreak == nil {
            state.pendingBreakSince = Date()
        }
        state.pendingBreak = next
    }

    private func begin(_ next: Phase, minutes: Int) {
        state.phase = next
        state.phaseDuration = TimeInterval(max(1, minutes) * 60)
        state.endDate = Date().addingTimeInterval(state.phaseDuration)
        state.pausedRemaining = nil
    }

    private func reset() {
        state.phase = .idle
        state.endDate = nil
        state.pausedRemaining = nil
        state.workStartedAt = nil
    }

    /// `announce: false` ends it quietly (one that ran out while the app wasn't running).
    private func finishPhase(completed: Bool, announce: Bool = true) {
        switch phase {
        case .idle: return
        case .work:
            let cycleBefore = state.cycleCount, startedAt = state.workStartedAt, elapsed = elapsed()
            let recorded = record(completed: completed, endedAt: min(Date(), state.endDate ?? Date()))
            if isLive { SessionEffects.revert() }
            if completed { state.cycleCount += 1 }
            let long = state.cycleCount >= Pref.longBreakEvery
            if long { state.cycleCount = 0 }
            reset()
            setPendingBreak(long ? .longBreak : .shortBreak)
            state.lastFinished = .init(elapsed: elapsed, startedAt: startedAt, cycleBefore: cycleBefore,
                                       recorded: recorded, completed: completed, day: stats.todayKey)
            if completed && announce { announceEnd(sound: "Glass") }
        case .shortBreak, .longBreak:
            reset()
            if completed && announce { announceEnd(sound: "Hero") }
        }
    }

    private func announceEnd(sound: String) {
        if isLive && Pref.playSound.bool { NSSound(named: sound)?.play() }
        onPhaseEnded?()
    }
    /// Returns whether it was long enough to be recorded.
    @discardableResult
    private func record(completed: Bool, endedAt: Date = Date()) -> Bool {
        guard state.workStartedAt != nil else { return false }
        let elapsed = elapsed()  // planned minus remaining excludes paused time
        state.workStartedAt = nil
        guard elapsed >= 60 else { return false }
        stats.record(.init(intention: intention, seconds: elapsed, endedAt: endedAt, completed: completed))
        // The next session takes the name it was planned with.
        let next = stats.note(at: stats.today.entries.count).title
        if !next.isEmpty { intention = next }
        return true
    }

    // MARK: Time passing
    /// Instead of ticking every second, wake once at the next event: the phase ending, or the break offer lapsing.
    private func stateChanged() {
        guard isLive, !persistScheduled else { return }
        persistScheduled = true
        // Several fields change together; save and reschedule once they've all landed.
        Task { @MainActor [weak self] in
            self?.persist()
            self?.scheduleDeadline()
        }
    }

    private func scheduleDeadline() {
        deadline?.invalidate()
        deadline = nil
        let lapse = state.pendingBreakSince.map { $0.addingTimeInterval(TimeInterval(pendingBreakMinutes() * 60)) }
        guard let next = [state.endDate, pendingBreak == nil ? nil : lapse].compactMap({ $0 }).min() else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { TimerModel.live?.deadlinePassed() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        deadline = timer
    }

    func deadlinePassed() {
        let now = Date()
        if pendingBreak != nil, let since = state.pendingBreakSince,
           now.timeIntervalSince(since) >= TimeInterval(pendingBreakMinutes() * 60) {
            setPendingBreak(nil)
        }
        if let end = state.endDate, now >= end { finishPhase(completed: true) }
        scheduleDeadline()
    }

    /// Overnight, or after hours away, an idle timer goes back to "Deep Work" instead of carrying the old name.
    func forgetStaleTitle(now: Date = Date()) {
        guard phase == .idle, !intention.isEmpty else { return }
        let lastUsed = max(intentionSetAt, stats.today.entries.last?.endedAt ?? .distantPast)
        if !Calendar.current.isDate(lastUsed, inSameDayAs: now) || now.timeIntervalSince(lastUsed) > 4 * 3600 { intention = "" }
    }
    private func dayChanged() {
        forgetStaleTitle()
        guard stats.checkDay() else { return }
        setPendingBreak(nil)
    }

    // MARK: Surviving a restart
    private static let snapshotKey = "timer.snapshot"
    /// Saves the timer now. Call before the process exits.
    func persist() {
        persistScheduled = false
        guard isLive, let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: Self.snapshotKey)
    }
    /// Picks up where the previous run left off. True if a focus session is still running (blocking and Focus stay on).
    func restoreSession() -> Bool {
        guard isLive, let data = UserDefaults.standard.data(forKey: Self.snapshotKey),
              var saved = try? JSONDecoder().decode(TimerState.self, from: data) else { return false }
        if saved.pendingBreak == nil {
            saved.pendingBreakSince = nil
            saved.lastFinished = nil
        } else if saved.pendingBreakSince == nil {
            saved.pendingBreakSince = Date()  // Saved by a build without it: the offer runs from now.
        }
        if saved.phase == .idle { saved.endDate = nil; saved.pausedRemaining = nil; saved.workStartedAt = nil }
        state = saved
        if let end = state.endDate, Date() >= end {
            // It ran out while the app wasn't running. Only announce it if that was moments ago.
            finishPhase(completed: true, announce: Date().timeIntervalSince(end) < 600)
            return false
        }
        return phase == .work
    }
}
