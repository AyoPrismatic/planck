# Changelog

## ayoprismatic/planck 1.0.2

- Enabled strict checking and optimization level 2 across the package and its tests.
- Reused the sort output as a FIFO, removed redundant graph lookups, and marked
  the numeric adjacency scan for native compilation. Cached order and tie order are unchanged.
- Avoided shifting the phase list during system replacement, building unused hook
  contexts, formatting cycle errors on successful runs, and clearing drained event queues.
- Backported argument forwarding in `isNot`, boxed Roblox-TS `onEvent` conditions,
  a clearer error for unregistered systems, and event listener and phase types
  from YetAnotherClown/planck (3fbc1fb, a8c14b8, 83c066c, 50df03f, 7fb81ed, 16bd3ab).
- Added regression cases for these scheduler and condition changes. The Matter hook
  tests adapt the sibling plugin's 0.3 hook registration on test schedulers only.

## ayoprismatic/planck 1.0.1

- Faster dependency graph construction and uncached sorting.
- System dispatch checks for a closed runner only after a failed resume.
- No public API changes.

## ayoprismatic/planck 1.0.0

Fork of `yetanotherclown/planck@0.2.0` (07291a4). Same public API. Every fix has a test in `test/spec.luau` of the
repository (`lune run test/spec`), which also runs the upstream Jest suites. Not tested in Studio. The website
documents newer versions: `addHook`, cleanup functions and the `SystemCleanup` hook are not part of 0.2.0.

### Fixed

- Inserting a phase threw away the systems it already had.
- Events of different instances with the same name, or different signals of one instance, were treated as one event.
- `replaceSystem` lost the run conditions, and ignored the `name` of a system table.
- `run()`, `removeSystem()` and run conditions did not work with system tables.
- A system that removed itself made the phase skip the next one. Systems that are moved or removed while their phase
  runs no longer run there, systems added meanwhile do.
- A system that runs the scheduler broke the outer run. Call hooks that yield no longer get in each other's way.
- A circular event group threw on every event, it is reported once per 10 seconds.
- An error hook that throws stopped the frame, and an error that is a table was lost.
- A system that closes its thread later made the next run disappear silently.
- A run condition that removes its own system stopped the frame.
- `editSystem(system, nil)` removed the system, then threw.
- `onEvent` conditions: disconnected ones stayed in memory. Removing a system or cleaning up a scheduler disconnected
  conditions that another scheduler still used, and never those behind `isNot`.
- Conditions of the Startup pipeline used up its only run when they said no. Startup now waits for them.
- Arguments of `Scheduler.new` and of events lost their trailing nils.
- A function that was added twice, or replaced another registered one, came back after it was removed.
- Renaming an instance, or using `RunService.Heartbeat` instead of `RunService, "Heartbeat"`, made a second event group.
  A connection that failed once could not be tried again.
- Methods given by name (`onEvent(t, "connect")`) were called without their object.
- `cleanup()` stopped at the first error. It can be called twice.
- `getDeltaTime()` threw in a system that replaced or removed itself.
- Phases and pipelines without a name had the name of the script, but not the line.
- The idle thread kept what the last system returned.
- Types: `Pipeline:insertBefore` (Luau), the third result of `onEvent` (TypeScript).
- `runAll` runs event groups in the order they were made, as documented.
- Call hooks get `scheduler`, which was always nil.
- A run condition that is added twice to the same thing counts once.

### Faster (medians of offline Lune runs against 0.2.0)

- 100 systems: -44 to -46%, with a SystemCall hook -30 to -33%.
- 50 empty phases: -81%. The order of a graph is only computed when it changed.
- Collecting 5000 events: -94%.

### Not changed

- Inserting the same phase twice on one event runs its systems twice.
- `replaceSystem` ignores the `runConditions` of a system table.
- A run condition that throws stops the rest of that run.
- A function that is added twice runs twice.
