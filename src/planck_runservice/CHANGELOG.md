# Changelog

## ayoprismatic/planck-runservice 1.0.2

- Enable strict checking and optimization level 2 throughout the package.
- Construct phases and pipelines directly, following upstream `ba4baf2`. Keep the fork's exported types, event order,
  duplicate guard and per-scheduler Heartbeat setup.
- Add an offline REngine test for server and client frame order, delta time, duplicate registration and cleanup.

## ayoprismatic/planck-runservice 1.0.0

Fork of `yetanotherclown/planck-runservice@0.2.0` (07291a4) on `ayoprismatic/planck`. Same public API. Every fix has a
test in `test/spec.luau` of the repository.

### Fixed

- All schedulers shared one Heartbeat graph: a phase that one of them inserted ran in all of them.
- `scheduler:runAll()` ran the Heartbeat systems twice, the first time past the conditions of the pipeline. It runs the
  events in the order of a frame.
- Systems and phases that were added before the plugin never ran on Heartbeat. They run before `Update`.
- Adding the plugin twice ran every system twice.
- TypeScript: the plugin has no `cleanup()`.

### Good to know

- Each scheduler takes a copy of `Pipelines.Heartbeat` when the plugin is added. Change the pipeline itself before that.
- The plugin already inserts all its phases. `scheduler:insert(Phases.PreRender)` without an event puts the phase into
  Heartbeat as well, so its systems run twice per frame (as upstream).
- A pipeline that is inserted without an event does nothing on Heartbeat (as upstream).
