# Changelog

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
- Disconnected `onEvent` conditions stayed in memory.
- `runAll` runs event groups in the order they were made, as documented.
- Call hooks get `scheduler`, which was always nil.
- A run condition that is added twice to the same thing counts once.

### Faster (medians of offline Lune runs against 0.2.0)

- 100 systems: -44 to -49%, with a SystemCall hook -29 to -40%.
- 50 empty phases: -81%. The order of a graph is only computed when it changed.
- Collecting 5000 events: -95%.

### Not changed

- `isNot(onEvent(...))` is not disconnected by `removeSystem` or `cleanup`.
- Inserting the same phase twice on one event runs its systems twice.
- `replaceSystem` ignores the `runConditions` of a system table.
