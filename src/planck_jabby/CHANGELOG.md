# Changelog

## ayoprismatic/planck-jabby 1.0.0

Fork of `yetanotherclown/planck-jabby@0.2.0` (07291a4) on `ayoprismatic/jabby`. Same public API. Every fix has a test
in `test/spec.luau` of the repository.

### Fixed

- Startup systems were marked as paused, and sent to all viewers, on every system call.
- A system that removes itself broke the next system call.
- Replacing a system (hot reload) lost its paused state and its history.
- Adding a system twice left a dead entry in the list.

### Faster

- 105 systems with Planck and this plugin: -31 to -36% against 0.2.0 (medians of offline Lune runs). One function per
  system is reused.
