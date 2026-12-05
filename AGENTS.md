# Rules for agents working on Deep End

Deep End is a menu-bar focus timer. It does nothing while idle and stays small. These rules hold that line.
They are strict: break one only when the user tells you to, and say which one you broke.

## Done means all of this

1. `swift build -c release 2>&1 | grep -E "warning|error"` prints nothing. No warnings, ever.
2. `swift test` passes.
3. `./build.sh` succeeds (it installs to `~/Applications` and relaunches; a running session must carry on).
4. You checked the change in the running app, or you told the user exactly what you could not check.
5. The line count did not grow without a reason you gave (see Size).

## Toolchain (Command Line Tools, no Xcode)

- Build with SwiftPM only. Never add an Xcode project, `.xcodeproj`, or a dependency on Xcode.
- **No `@State`.** Its macro plugin ships only with Xcode, so the build fails. Use `@Local` (in `UI/Kit.swift`).
- `@Observable`, `@Environment(Type.self)`, `@Bindable` and Swift Testing work. Use them.
- No new package dependencies. Everything here is AppKit, SwiftUI, Foundation and Darwin.
- Leave `Sources/DeepWorkFocus`, `Sources/DeepEndRelease`, `release.sh` and `.github/workflows` alone unless the task is about them.

## Performance: nothing runs while idle

- **No polling and no repeating timers to watch state.** Schedule one-shot work at the next deadline
  (`TimerModel.scheduleDeadline`), or listen for a notification (`.NSCalendarDayChanged`, Spotify's
  `PlaybackStateChanged`, KVO through `PrefObserver`). The only repeating timers allowed are the menu-bar ticker,
  which runs only during an unpaused phase and fires when the second or ring step changes, and the update check.
- **The popover's content exists only while it is open** (`PopoverState.isOpen`). Never keep views, timers or
  observers alive for a closed popover.
- `TimelineView` only where something visibly changes on a clock, and at the slowest schedule that looks right.
  The dial is the only per-second one.
- Never run a process or touch the disk on the main thread. Use `Shell.run` (async) or `Shell.spawn`.
- Cache what is drawn more than once (see `MenuBarIcon`, `SiteIconStore`). Don't format or allocate in a hot path.
- Persist only what changed (`StatsStore` writes one day; `TimerModel` coalesces saves).
- If you add anything that wakes the app, measure idle afterwards: `top -l 2 -pid $(pgrep -x DeepWorkTimer) -stats cpu,idlew`
  must show 0.0% CPU and no idle wakeups with the popover closed and no session running.

## Structure: one place for each thing

| Concept | Its one home | Don't |
|---|---|---|
| Timer state and every timer action | `Model/Timer.swift` (`TimerModel`, `TimerState`) | Change `state` from a view, URL handler or tool except through a `TimerModel` method |
| Settings | `Model/Prefs.swift` (`enum Pref`) | Use a raw `UserDefaults` key string or a second default value anywhere else |
| Daily stats | `Model/Stats.swift` (`StatsStore`) | Read or write `stats.*` keys directly |
| Running tools | `Effects/Shell.swift` | Create a `Process` anywhere else (exceptions: `Relaunch`, which must outlive the app, and the MCP bridge's `open`) |
| Session side effects | `Effects/SessionEffects.swift` | Turn blocking, Focus, wallpaper or icons on or off from UI code |
| Agent tools | `Agents/AgentTools.swift`, one table | Add a second MCP server, target or protocol path |
| Colors, animations, shared controls | `UI/Kit.swift` (`Theme`, `GlassButton`, `CircleButton`, `Hoverable`) | Hard-code a color or spring, or write a new button style that duplicates one |

- **Commands are shared.** The popover, `deepwork://` URLs and MCP tools call the same `TimerModel` methods
  (`start`, `addTime`, `requireRunning`, …). A new action is one method there, then thin callers.
- **A new setting** is one `Pref` case: its default, and its agent schema if agents may change it. Views read it with
  `@AppStorage(.name) private var name: Type`. Code that reacts to it uses `PrefObserver([.name])`.
- **A new agent tool** is one entry in `AgentTools.tools`. Never rename or remove a tool or change its arguments:
  agents depend on them (`toolNamesStayTheSame` guards this). Errors are `ToolError` with a sentence a person can act on.
- **Saved data is a contract.** `timer.snapshot`, `stats.*` and every `Pref` key must keep reading what earlier
  versions wrote. Change a format only with a test that decodes the old one (see `readsSnapshotsWrittenByEarlierBuilds`).
- No new top-level folder or target without a reason the user agreed to. Put code in the folder whose row in the
  README table describes it.
- Everything that touches UI or app state is `@MainActor`. Don't silence concurrency warnings with `@unchecked
  Sendable` or `nonisolated(unsafe)`; fix the isolation.

## Size

- The app (`Sources/DeepWorkTimer`) is about 5,100 lines. Treat that as a budget, not a floor.
  Check with `find Sources/DeepWorkTimer -name '*.swift' | xargs wc -l | tail -1`.
- A fix or refactor should leave the count the same or lower. A feature may add lines; say how many and why.
- Before writing code, look for what already does it. Extend it rather than adding a near-copy.
- Delete dead code in the same change that makes it dead. No commented-out code, no unused parameters, no "for later".
- No wrappers, protocols, managers or abstractions with one user. Three similar lines beat a helper used once.
- No debug-only screens, demo tools or showcase targets in `Sources`.

## Style

- Comments say **why**, or what a reader can't see from the code. One line where possible. Never restate the code,
  narrate a change, or say what used to be there.
- A `///` doc comment on a type or a non-obvious function, in plain words. None on the obvious.
- Name things for what they are to the user (`pendingBreak`, `addTime`), not how they work.
- Keep the file's existing density: one-line `guard`/`if` bodies are fine; don't reformat code you didn't change.
- User-facing text: short, plain, sentence case, no exclamation marks. Error messages say what to do next.

## Tests

- Tests live in `Tests/DeepEndTests.swift` (Swift Testing, `@MainActor` suites).
- Build models for tests with `live: false` and `StatsStore(days: [:])` so they don't play sounds or touch real data.
- Add a test when you change timer behaviour, parsing, stats, saved formats or the tool list. Test what the user
  would notice, not internals. A test that can't fail is worse than none.

## Never

- Break a feature to save lines or time. Every behaviour that works today must keep working.
- Weaken the agent socket's security (same-user check, `0600`, nothing on the network).
- Commit or push unless the user asks. Work on a branch, not `main`.
- Claim something works that you didn't run. Say what you verified and what you didn't.
