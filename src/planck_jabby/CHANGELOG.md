# Changelog

## ayoprismatic/planck-jabby 1.0.2

- Keep a startup system runnable if it moves itself to a regular phase.
- Finish an in-flight call when an earlier hook removes the system before Jabby sees it.
- Reuse the cache entry when a wrapper changes and combine phase and resume updates.
- Enable strict checking and optimization level 2 in the plugin and its standalone tests.

## ayoprismatic/planck-jabby 1.0.1

- Cached calls for regular systems skip startup pause checks. The public API is unchanged.

## ayoprismatic/planck-jabby 1.0.0

Fork of `yetanotherclown/planck-jabby@0.2.0` (07291a4) on `ayoprismatic/jabby`. Same public API. Every fix has a test
in `test/spec.luau` of the repository.

### Fixed

- Startup systems were marked as paused, and sent to all viewers, on every system call.
- A system that removes itself broke the next system call.
- Replacing a system (hot reload) lost its paused state and its history.
- Adding a system twice, or replacing one with a registered system, left a dead entry in the list.
- Systems in any phase named "Startup", and startup systems that moved to another phase, stayed paused.
- Startup systems are shown as paused when they are done, also without other systems. They can still be run by hand.
- `editSystem` left the old phase in the list.
- A system that is removed while another hook waits errored.

### Not changed

- `cleanup()` doesn't remove the scheduler from Jabby, which has no function for that.
- Adding the plugin twice shows the scheduler twice.
- `getDeltaTime()` after a pause counts from the last attempt, not from the last run.

### Faster

- 105 systems with Planck and this plugin: -30 to -33% against 0.2.0 (medians of offline Lune runs). One function per
  system is reused.
