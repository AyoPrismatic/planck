# Changelog

## ayoprismatic/planck-runservice 1.0.0

Fork of `yetanotherclown/planck-runservice@0.2.0` (07291a4) with the same code, on `ayoprismatic/planck`. Nothing to
speed up: the plugin only builds phases and pipelines. Added tests to `test/spec.luau` of the repository.

### Good to know (as upstream)

- Add the plugin before any system: systems that went into the default phase earlier don't run on Heartbeat.
- `scheduler:runAll()` runs the Heartbeat systems twice with this plugin, let the events run them.
- The plugin already inserts all its phases. Inserting `Phases.PreRender` and the others again on their event runs
  their systems twice per frame.
