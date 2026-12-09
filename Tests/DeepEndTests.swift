import Foundation
import Testing
@testable import DeepWorkTimer

@MainActor
struct TimerTests {
    init() { Pref.registerDefaults() }

    /// A session that started 40 minutes ago with 10 minutes left.
    private func running(cycle: Int = 0) -> TimerModel {
        let now = Date()
        return TimerModel(state: TimerState(phase: .work, endDate: now.addingTimeInterval(600), phaseDuration: 3000,
                                            cycleCount: cycle, workStartedAt: now.addingTimeInterval(-2400)),
                          stats: StatsStore(days: [:]), live: false)
    }

    @Test func pauseResumeAndAdjust() {
        let timer = running()
        timer.pause()
        #expect(timer.isPaused && abs(timer.remaining() - 600) < 1)
        timer.adjust(minutes: -20)  // never below one minute left
        #expect(timer.remaining() == 60)
        timer.resume()
        #expect(!timer.isPaused && abs(timer.remaining() - 60) < 1)
        timer.setRemaining(1800)
        #expect(abs(timer.remaining() - 1800) < 1 && abs(timer.elapsed() - 2400) < 1)
    }

    @Test func oldTitleGoesBackToTheDefault() {
        let timer = TimerModel(stats: StatsStore(days: [:]), live: false)
        timer.intention = "Reading"
        timer.forgetStaleTitle(now: Date().addingTimeInterval(1))
        #expect(timer.intention == "Reading")
        timer.forgetStaleTitle(now: Date().addingTimeInterval(86_400))  // the next day
        #expect(timer.intention == "")
        let busy = running()
        busy.intention = "Writing"
        busy.forgetStaleTitle(now: Date().addingTimeInterval(86_400))  // never mid-session
        #expect(busy.intention == "Writing")
    }

    @Test func stopLogsAnEarlyFinish() throws {
        let timer = running()
        timer.stop()
        let entry = try #require(timer.stats.today.entries.first)
        #expect(timer.phase == .idle && !entry.completed && abs(entry.seconds - 2400) < 1)
        #expect(timer.stats.today.sessions == 0)
    }

    /// A session whose time ran out a moment ago, finished the way the deadline timer does it.
    private func finished(cycle: Int = 0) -> TimerModel {
        let now = Date()
        let timer = TimerModel(state: TimerState(phase: .work, endDate: now.addingTimeInterval(-1), phaseDuration: 3000,
                                                 cycleCount: cycle, workStartedAt: now.addingTimeInterval(-3001)),
                               stats: StatsStore(days: [:]), live: false)
        timer.deadlinePassed()
        return timer
    }

    @Test func finishingOffersABreakAndLongBreaksComeEveryFew() {
        let timer = finished()
        #expect(timer.breakReady && timer.pendingBreak == .shortBreak && timer.stats.today.sessions == 1)
        #expect(finished(cycle: Pref.longBreakEvery - 1).pendingBreak == .longBreak)
        timer.startBreak()
        #expect(timer.phase == .shortBreak && !timer.breakReady)
    }

    @Test func skipStartsTheBreakWithoutCountingTheSession() {
        let timer = running(cycle: Pref.longBreakEvery - 1)
        timer.skip()
        #expect(timer.phase == .shortBreak && timer.stats.today.sessions == 0)
    }

    @Test func continuingAFinishedSessionMakesItOneSession() throws {
        let timer = finished()
        #expect(timer.canContinueSession)
        try timer.addTime(10)
        #expect(timer.phase == .work && timer.stats.today.entries.isEmpty && timer.stats.today.sessions == 0)
        #expect(abs(timer.phaseDuration - 3600) < 2 && abs(timer.remaining() - 600) < 1 && !timer.breakReady)
    }

    @Test func startRefusesWhileRunningAndResumesWhenPaused() throws {
        let timer = running()
        #expect(throws: ToolError.self) { try timer.start() }
        timer.pause()
        try timer.start()
        #expect(!timer.isPaused && timer.phase == .work)
    }

    @Test func addTimeNeedsSomethingRunning() {
        let idle = TimerModel(stats: StatsStore(days: [:]), live: false)
        #expect(throws: ToolError.self) { try idle.addTime(5) }
    }

    @Test func theNextSessionTakesItsPlannedName() {
        let timer = running()
        timer.intention = "Inbox"
        timer.stats.setNote(SessionNote(title: "Essay", points: [.init(text: "Outline")]), at: 1)
        timer.stop()
        #expect(timer.intention == "Essay" && timer.stats.today.entries.first?.intention == "Inbox")
        #expect(timer.stats.note(at: 1).points.map(\.text) == ["Outline"])
        let unplanned = running()
        unplanned.intention = "Reading"
        unplanned.stop()
        #expect(unplanned.intention == "Reading")  // nothing planned: the name carries on as before
    }

    @Test func addingAndRemovingSessionsMovesTheGoalAndTheNotes() {
        Pref.workMinutes.set(50); Pref.dailyGoalMinutes.set(150)
        let timer = TimerModel(stats: StatsStore(days: [:]), live: false)
        timer.intention = "Inbox"
        timer.stats.setNote(SessionNote(title: "Essay"), at: 1)
        #expect(timer.addSession(after: -1) == 1)  // never ahead of the next session
        #expect(Pref.dailyGoalMinutes.int == 200 && timer.sessionName(at: 1) == "" && timer.sessionName(at: 2) == "Essay")
        timer.removeSession(at: 1)
        #expect(Pref.dailyGoalMinutes.int == 150 && timer.sessionName(at: 1) == "Essay")
        timer.removeSession(at: 0)  // the next one: the one after it moves up and takes the title
        #expect(timer.intention == "Essay" && Pref.dailyGoalMinutes.int == 100)
        let busy = running()
        #expect(!busy.canRemoveSession(at: 0) && busy.canRemoveSession(at: 1))
    }

    @Test func renamingASessionWritesTheTitleOrItsNote() {
        let timer = TimerModel(stats: StatsStore(days: [:]), live: false)
        timer.stats.setNote(SessionNote(title: "Old", points: [.init(text: "Intro")]), at: 1)
        timer.setSessionName("Inbox", at: 0)  // the next session is the title
        timer.setSessionName("Essay", at: 1)
        #expect(timer.intention == "Inbox" && timer.sessionName(at: 1) == "Essay" && timer.stats.note(at: 1).points.count == 1)
        timer.stats.record(.init(intention: "Inbx", seconds: 1500, endedAt: .now, completed: true))
        timer.setSessionName("Inbox zero", at: 0)  // a finished session's record
        #expect(timer.stats.today.entries[0].intention == "Inbox zero" && timer.stats.today.entries[0].seconds == 1500)
    }

    @Test func readsDaysSavedBeforeSessionNotes() throws {
        let json = #"{"day":"2026-12-01","sessions":1,"focusSeconds":3000,"entries":[{"intention":"Inbox","seconds":3000,"endedAt":786543210,"completed":true}]}"#
        let day = try JSONDecoder().decode(DailyStats.self, from: Data(json.utf8))
        #expect(day.notes.isEmpty && day.entries.count == 1)
        var planned = day
        planned.notes = [SessionNote(title: "Essay", points: [.init(text: "Intro", done: true)])]
        let again = try JSONDecoder().decode(DailyStats.self, from: JSONEncoder().encode(planned))
        #expect(again.notes == planned.notes)
    }

    @Test func readsSnapshotsWrittenByEarlierBuilds() throws {
        // As v0.2.0 wrote it: dates as seconds since 2001, nil fields left out.
        let json = #"{"phase":"idle","phaseDuration":3000,"cycleCount":2,"pendingBreak":"shortBreak","pendingBreakSince":786543210,"lastFinished":{"elapsed":3000,"cycleBefore":1,"recorded":true,"completed":true,"day":"2025-12-04"}}"#
        let state = try JSONDecoder().decode(TimerState.self, from: Data(json.utf8))
        #expect(state.phase == .idle && state.pendingBreak == .shortBreak && state.cycleCount == 2)
        #expect(state.lastFinished?.elapsed == 3000 && state.endDate == nil)
        let keys = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any]
        #expect(Set(keys?.keys ?? [:].keys) == ["phase", "phaseDuration", "cycleCount", "pendingBreak", "pendingBreakSince", "lastFinished"])
    }
}

@MainActor
struct ParsingTests {
    @Test func typedTimes() {
        let cases: [String: Int?] = ["45": 45, "45m": 45, "45min": 45, "1:30": 90, "1h30": 90, "1h 30m": 90, "1.5h": 90, "2h": 120,
                                     "": nil, "1:75": nil, "abc": nil]
        for (text, minutes) in cases { #expect(TimerModel.parseMinutes(text) == minutes, "\(text)") }
    }

    @Test func formats() {
        #expect(TimerModel.format(3000) == "50:00" && TimerModel.format(3600) == "1:00:00" && TimerModel.format(59.2) == "1:00")
        #expect(DailyStats.durationText(300) == "5m" && DailyStats.durationText(5400) == "1h 30m" && DailyStats.durationText(7200) == "2h")
    }

    @Test func domains() {
        #expect(SiteBlocker.normalize("https://www.Reddit.com/r/foo") == "reddit.com")
        #expect(SiteBlocker.normalize("news.ycombinator.com") == "news.ycombinator.com")
        #expect(SiteBlocker.normalize("not a site") == nil && SiteBlocker.normalize("localhost") == nil)
    }

    @Test func spotifyLinks() {
        #expect(MusicController.spotifyURI(from: "https://open.spotify.com/playlist/abc?si=1") == "spotify:playlist:abc")
        #expect(MusicController.spotifyURI(from: "https://open.spotify.com/intl-de/album/xyz") == "spotify:album:xyz")
        #expect(MusicController.spotifyURI(from: "spotify:track:1") == "spotify:track:1")
        #expect(MusicController.spotifyURI(from: "https://example.com/playlist/abc") == nil)
    }

    @Test func versions() {
        #expect(Updater.isVersion("0.10.0", newerThan: "0.9.2") && Updater.isVersion("1.0", newerThan: "0.9.9.9"))
        #expect(!Updater.isVersion("0.2.0", newerThan: "0.2") && !Updater.isVersion("0.1.9", newerThan: "0.2.0"))
    }
}

@MainActor
struct PlanTests {
    @Test func plansTheRestOfTheGoal() {
        let done = [DailyStats.Entry(intention: "A", seconds: 3000, endedAt: Date(), completed: true)]
        let plan = SessionPlan(done: done, current: (length: 3000, elapsed: 1500, title: "B"), sessionLength: 3000, goal: 4 * 3000)
        #expect(plan.segments.map(\.kind) == [.done(completed: true), .current(progress: 0.5), .planned, .planned])
        #expect(plan.segments[1].title == "B")
    }

    @Test func capsPlannedSegments() {
        let plan = SessionPlan(done: [], current: nil, sessionLength: 300, goal: 720 * 60)
        #expect(plan.segments.count == SessionPlan.maxPlanned && plan.segments.first?.kind == .next)
    }
}

@MainActor
struct AgentToolTests {
    @Test func toolNamesStayTheSame() {
        #expect(AgentTools.tools.map(\.name) == [
            "get_status", "get_history", "start_session", "pause", "resume", "end_session", "skip_to_break", "add_time",
            "set_time_remaining", "rename_session", "start_break", "skip_break", "get_blocklist", "set_blocking", "set_category",
            "block_sites", "unblock_sites", "create_category", "delete_category", "get_settings", "update_settings", "control_music", "show",
        ])
    }

    @Test func answersTheHandshake() throws {
        let reply = try #require(AgentTools.handle(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8)))
        let result = (try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["result"] as? [String: Any]
        #expect(result?["protocolVersion"] as? String == "2025-03-26")
        #expect(AgentTools.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
    }
}
