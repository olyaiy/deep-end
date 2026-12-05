# Deep End refactor plan (ambitious version)

**Targets:** 7,709 → **about 3,850 lines of app code (−50%)**; new code from scratch **≤ 7%**
(mostly tests); **zero work when nothing is visibly changing**; every feature, saved format and
external contract kept.

The first draft cleaned up the code as it is. This one changes its shape: one command layer, the timer
as a pure state machine, session effects behind one protocol, a settings table that generates its own
UI and agent API, the MCP bridge folded into the app binary, and a popover that does no work while it's closed.

---

## 1. Diagnosis (short version)

**Measured** (installed v0.2.0, idle, popover closed): **1.3–1.7% CPU, ~17 wakeups/s, 44 MB.**
It should be about 0.

| Cause | Where |
|---|---|
| A forever 1 Hz `now` tick on an `ObservableObject` re-renders the whole 1,164-line popover (hidden or not), redraws the menu-bar image and rebuilds any open popover | `TimerModel.init`, `MenuBarController.updateButton` |
| `HistoryView()` decodes 182 days in its default argument and does O(n²) date maths in `body`; it's embedded in 3 places | `HistoryView` |
| Two observers react to *every* UserDefaults write in the process | `MenuBarController`, `SessionEffects.watchSettings` |
| Stats re-read from disk in loops from 7 call sites; `TimerModel.week` reloaded but never read | `DailyStats.load` |
| Spotify polled with AppleScript every 2 s while open | `MusicController.setVisible` |
| `launchctl`, `claude mcp add` and 4K wallpaper rendering run on the main thread | `FocusController`, `AgentClient`, `DefaultWallpaper` |

**Why it's big.** The same rules are written in up to 3 places:
- the "start / add time" logic exists in `URLCommands`, `AgentTools` and `MenuContentView`;
- settings are declared 4 times (`Prefs`, `@AppStorage` literals in each view, `AgentTools.settings`, `LiveSettings`);
- 4 hand-rolled "persisted active flag + apply/revert/resume" patterns;
- 6 `Process` blocks; 2 copies of the socket code;
- 8 one-property state classes (because `@State` doesn't compile with the CLT, which I verified);
- about 15 parallel `switch phase` computed properties in the popover;
- 447 lines of screenshot tooling plus preview hooks compiled into the shipping app;
- about 450 lines nothing references.

**Verified enablers** (compiled in a scratch package with this exact toolchain):
- `@Observable`, `@Environment(Model.self)` and local `@Bindable` work.
- A 10-line `@Local` property wrapper (a `DynamicProperty` over `@StateObject Box<V>`) behaves like
  `@State` with `$binding`, with no macro needed.
- `Text(timerInterval:countsDown:)` compiles. It's a countdown that updates itself without re-running any view code.

---

## 2. Hard constraints

- **Never edit `Sources/DeepWorkFocus/*` or `Resources/FocusHelper-Info.plist`.** Their hash decides
  whether the helper is reinstalled, and reinstalling it revokes Full Disk Access for every user.
- **Saved data stays byte-compatible**: `stats.*`, `timer.snapshot`, `block.settings`, `effects.*`,
  `music.playingForSession`, `lastIntention`, all `Prefs.Key`s. An update relaunches *mid-session*,
  and the new build restores the old build's snapshot.
- **Contracts stay identical**: `deepwork://` commands; MCP tool names, schemas and result shapes; the
  `~/Library/Application Support/Deep End/deepend-mcp` path agents are configured with; the socket
  path; bundle id; blocker helper, sudoers and LaunchAgent paths; update feed and signature check;
  SIGUSR1 relaunch and SIGTERM cleanup.
- **The look stays pixel-identical** (checked by diffing `--showcase` output), apart from anything
  listed under "decisions".

---

## 3. The big moves

### M1. One command layer: every surface dispatches the same `Command`
```swift
enum Command { case start(minutes: Int?, title: String?), pause, resume, togglePause, stop,
               skipToBreak, addTime(Int), setRemaining(Int), rename(String),
               startBreak, skipBreak, open(View) }
extension TimerModel { func perform(_ c: Command) throws }   // all the rules, once
```
- `URLCommands` becomes a ~15-line URL → `Command` parser.
- Each MCP tool becomes `perform(...)` followed by `status()`.
- Popover buttons and keyboard shortcuts call `perform`.
- Rules like "start ends a running break first, resumes a paused session, refuses if one is
  running" and "+N after a finished session continues it" live in **one** place instead of three.
- Errors are the MCP's existing messages, so the agent-visible text doesn't change.

### M2. The timer as a pure state machine
- `TimerState: Codable` **is** the existing snapshot (same JSON keys): phase, endDate,
  pausedRemaining, phaseDuration, cycleCount, pendingBreak, pendingBreakSince, workStartedAt, lastFinished.
- `mutating func handle(_ event: Event, now: Date) -> [Effect]` takes events (the commands plus
  `.phaseEnded`, `.breakOfferLapsed`, `.dayChanged`) and returns effects (`.startSession(continuing:)`,
  `.endSession`, `.record(Entry)`, `.unrecord`, `.announce(Transition)`).
- `TimerModel` (`@Observable`) holds `state` with **one** `didSet { persist() }`, runs the effects,
  and schedules the next one-shot timer from `state.nextDeadline` (phase end or break-offer lapse).
  There's **no `now` and no tick loop**.
- Result: the 9 mirrored properties, the separate `Snapshot`, 9 `didSet`s, `preview(...)` and the
  ticker all go. The state machine can be unit-tested with plain dates.

### M3. Stats in memory
- `StatsStore` (`@Observable`) loads every `stats.*` key once and writes only the day that changed
  (same format).
- `today`, `history(days:)`, recent titles, MCP `get_history` and History all read from memory.
- Day keys come from `Calendar` components, not a `DateFormatter`.
- `HistoryModel` derives the grid, week totals, streaks, insight and "worked on" in single O(n)
  passes, computed when History opens or the store changes, never in `body`.

### M4. Session effects behind one protocol
```swift
protocol SessionEffect { var activeKey: String { get }   // the existing UserDefaults key
                         var isEnabled: Bool { get }; func apply(); func revert() }
```
- `SiteBlocking`, `FocusAndWallpaper`, `DesktopIcons` and `SessionMusic` implement it.
- One coordinator runs apply, revert, resume after relaunch, crash recovery (`revert` anything whose
  key is still set) and the mid-session "setting changed, re-apply this effect" logic, keeping
  today's apply and revert **order**.
- This replaces 4 copies of the flag logic, `LiveSettings` and the global `didChangeNotification` observer.

### M5. One settings table that generates its UI and its agent API
```swift
struct Setting { key, defaultValue, kind (.int(range, step) / .bool / .choice / .text),
                 title, symbol, agentName, about, affects: SessionEffect.Type? }
```
- It drives `registerDefaults`, MCP `get_settings`/`update_settings` (`AgentTools.settings` goes),
  the Settings window's generic rows, the Quick Settings rows (a list of keys), and which effect to
  re-apply mid-session.
- The few custom rows stay hand-written: Focus mode picker, wallpaper chooser, playlist field,
  agents, updates, launch at login.
- Change observation is KVO on exactly the keys in the table, not on every UserDefaults write.

### M6. The MCP bridge becomes a dumb pipe inside the app binary
- `deepend-mcp` becomes a hard link to the main executable.
- `main` checks `argv[0]`: as `deepend-mcp` it never starts AppKit. It connects to the socket
  (launching the app with `--from-agent` if needed) and pipes stdin to the socket and the socket to stdout.
- The app answers *everything*, including `initialize` and `ping`, so the protocol lives in one place
  and the socket code exists once.
- The `DeepEndMCP` target is deleted. Existing agent configs keep working because the path is unchanged.
- The agent clients (Claude Code / Claude app / Codex) become a small table: detect path, config
  file, format, entry. Claude Code keeps using its CLI, now off the main thread.

### M7. The popover described as data
- One `Presentation` built from `(phase, paused, breakReady, confirmingEnd)` holds: title, caption,
  accent, dial fraction and drag mode, editability, the primary button (label, symbol, help,
  shortcut, tint, command), which secondary controls show, and which hidden shortcuts are live.
- That replaces about 15 parallel `switch phase` properties.
- The view splits into `DialView`, `TitleView`, `ActionsView` and `FooterView`, each taking only
  what it shows. Under `@Observable`, a dot hover no longer touches the dial and a rename no longer touches the dots.
- `blockButton`/`blockedLine` become one view with two styles; the three segment-description
  functions become one; the dead `middleRow`/`subtitle` branches go.

### M8. Zero-cost time
- **Popover**: its content is **mounted only while open**. Closed, the hosting view holds
  `EmptyView` (so no graph and less memory). Time-dependent leaves read the clock themselves:
  - the time label uses `Text(timerInterval:)`, or a 1-second `TimelineView` leaf if the
    digit-roll animation must stay (decision 2);
  - the dial ticks change at most once a minute.
- **Menu bar**: a timer exists only while a phase runs. The ring comes from a cache of 64 steps ×
  paused (drawn once each) and is set only when the step changes. The title is set only when its
  text changes, and only if "time in menu bar" is on.
- **Model**: one-shot timers at the next deadline, plus `NSCalendarDayChanged` and wake-from-sleep.
  Idle means **no timers at all**.

### M9. Music without polling
- Listen for Spotify's `com.spotify.client.PlaybackStateChanged` distributed notification (it
  carries player state, name and artist).
- AppleScript is used only for commands and for the artwork URL once per track change.
- This removes the 2 s poller, `refreshSoon` delays and `setVisible` plumbing.

### M10. Smaller simplifications
- **`@Local`** replaces `Flag`, `HoverState`, `HintText`, `HoveredSegment`, `HoveredDay`,
  `TimeEditState`, `BlockPickerUI`, `SettingsState` and every `StateObject(wrappedValue:)` init.
- **`Shell.run(...) async throws -> String`** replaces 6 `Process` blocks and takes them off main.
- **`SiteIconStore`** computes `Fit` once at load, from `CGImage` alpha.
- **Delete dead code**: `SessionBar` view, `MusicTail`, `NowPlayingRow`, `NowPlayingGlyph`,
  `IconButton`, `Phase.label`, `SessionDots.tooltip`, `plannedCount`, `weekdayInitial`, `TimerModel.week`.
- **Delete the dev tooling** (`Snapshot.swift`, `Showcase.swift`, preview inits, `sample*`) in the
  **last** phase, after it has served as the pixel-diff oracle for every phase before it (decision 1).
- `Combine` imports go; `NSLog` becomes `Logger`.

---

## 4. Line budget

| Area | Files today | Before | After | How |
|---|---|---|---|---|
| Popover | MenuContentView, TodayFooter, MusicFooter, SessionBar | 1,699 | 600 | M7, M8, M10, dead code |
| Agents + MCP | AgentControl, AgentSetup, DeepEndMCP | 1,110 | 520 | M1, M5, M6 |
| Session effects | SessionEffects, SiteBlocker, FocusController, MusicController | 950 | 560 | M4, M9, Shell |
| Timer, stats, settings, commands | TimerModel, Prefs, URLCommands | 645 | 380 | M1, M2, M3, M5 |
| Blocking UI | BlockPickerView | 565 | 330 | `@Local`, one row type, `SiteBlocker.isLocked` |
| Settings | SettingsView, QuickSettingsView | 490 | 260 | M5 |
| Kit | Theme, TimerRing, SiteIcons | 495 | 330 | dead code, Fit at load |
| History | HistoryView | 446 | 230 | M3 |
| App shell | DeepWorkTimerApp, MenuBarController, Relaunch | 343 | 200 | M6 entry point, M8 |
| Updater | Updater | 289 | 200 | Shell, fewer states |
| Dev tooling | Snapshot, Showcase | 447 | 0 | deleted last |
| **Untouched** | DeepWorkFocus, DeepEndRelease | 230 | 230 | constraint |
| **Total** | | **7,709** | **≈3,840 (−50%)** | |

**New code**:
- about 350 lines of tests;
- about 150 lines of new infrastructure (`Command`, `TimerState.handle`, `SessionEffect`,
  `Setting`, `@Local`, `Shell`, the pipe).

That's ≈ **6.5%**, within the 10% budget. Nothing is written for its own sake: each new piece
replaces two or more existing copies.

## 5. Expected performance

| Scenario | Today | After |
|---|---|---|
| Idle, closed | ~17 wakeups/s, 1.3–1.7% CPU | **0 timers**; wakes only for real events |
| Session, closed, time hidden | full popover tree + image redraw every second | one ring-image swap every `duration/64` (≈47 s for 50 min) |
| Session, closed, time shown | same | one status-item title change per second, nothing else |
| Popover open | whole tree every second, plus 182 decodes if History is open | one self-updating `Text`; the dial changes at most once a minute |
| Opening History / Settings | 182 decodes + O(n²) | O(n) over memory, computed once |
| Music UI open | AppleScript every 2 s | event-driven, 0 polls |
| Memory | 44 MB footprint | popover graph freed when closed, no Combine, no preview code; goal **< 30 MB** (to be measured) |

Per-second work in the common states goes from "re-evaluate everything" to nothing or a single
string. That's where "1000×" is real. Each claim gets checked with `top`, `sample` and Instruments
before and after.

---

## 6. Phases

Each phase is one PR. The app builds, runs and passes the checks after every one.

| # | Phase | Contents |
|---|---|---|
| 0 | **Safety net** | Swift Testing target; fixtures of real v0.2.0 snapshots and stats; golden JSON for MCP `tools/list`, `get_status`, `get_settings`, `get_blocklist`; `--showcase` baseline PNGs; perf baseline |
| 1 | **Delete and de-boilerplate** | Dead code; `@Local` replaces the 8 state classes; `Shell` |
| 2 | **Core** | M2 state machine, M1 command layer (URL, MCP and UI all dispatch), M3 `StatsStore` |
| 3 | **Speed** | M8 zero-cost time, `@Observable` everywhere, M7 popover split and presentation |
| 4 | **Effects and settings** | M4 protocol and coordinator, M5 registry (defaults, MCP, UI rows, KVO), M9 Spotify notifications |
| 5 | **Agents** | M6 MCP pipe in the main binary (`build.sh` makes the hard link; delete the target), agent-client table |
| 6 | **Views** | `HistoryModel`, Settings/Quick Settings from the registry, block picker, kit |
| 7 | **Finish** | Final pixel diff, then delete Showcase/Snapshot; folder layout (App/Model/Effects/Agents/UI); perf re-measure; full manual checklist |

**Checks after every phase:**
- `swift test`, including the state machine and the v0.2.0 snapshot restore;
- MCP golden files unchanged;
- `--showcase` pixel diff (light and dark, all scenes);
- `./build.sh` in-place update **during a running session**;
- the manual checklist: timer, dial, typed times, rename, ends and breaks, "+10", long break, dots
  and goal, blocking and lock, Focus, wallpaper incl. display unplug, desktop icons, `kill -9`
  recovery, music, all 10 `deepwork://` commands, every MCP tool from a real agent, agent
  connect/remove, auto-update from a local feed, appearance, login launch.

---

## 7. Decisions for you

1. **Dev tooling**: delete `--showcase`/`--snapshot`/`--preview` at the end (README screenshots by
   hand from then on)? It's about 550 lines, a big part of the 50%. Recommended: yes.
2. **Countdown text**: `Text(timerInterval:)` costs nothing but loses the per-second digit-roll
   animation. A 1-second `TimelineView` leaf keeps it and is still cheap, but only while the popover
   is open. Recommended: `TimelineView`, to stay pixel-identical.
3. **Setting ranges differ between the UI and MCP** (long break 5–90 vs 1–90, goal 30–720 vs 15–720,
   focus 5–120 vs 1–120). One table means one range each: take the UI's (stricter), or the MCP's?
   Recommended: the UI's ranges, with the MCP rejecting anything outside them.
4. **Bridge as a hard link to the app binary**: each connected agent's bridge process maps AppKit and
   SwiftUI from the shared cache (cheap, but more than today's tiny binary). Fine with that, or keep
   a separate small bridge target that shares the socket code?
