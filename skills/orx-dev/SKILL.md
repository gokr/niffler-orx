---
name: orx-dev
cluster: coding
description: "Deep ORX engine + norx Nim wrapper knowledge for building games: ORX config semantics (physics bodies/parts and flags, FX tracks, animation sets, input bindings, clocks, viewports), version-matched local source/doxygen/wiki lookup, and the norx API surface (module map, idiomatic patterns, wrapper pitfalls). Use for any game work on ORX/Norx. Does not cover maintaining the wrapper itself (that is norx-dev)."
tags: ["orx", "norx", "game-engine", "nim", "config", "physics", "fx", "input", "dokuwiki", "doxygen"]
dependencies: []
composes: []
similar_to: ["norx-dev", "coding-nim"]
called_by: []
authorization_required: false
scope: general
model_hint: claude-sonnet
embedding_hint: "orx norx engine config PartList CheckMask SelfFlags FX physics input joystick animation clock viewport wrapper.nim nim game development"
---

# ORX + Norx Game Development

## Static lookup (niffler-orx)

- Use `norx_api {"symbol":"orxObject_SetPosition"}` for the generated
  declaration or `{"symbol":"setPosition"}` for overloads. Check the first
  parameter's type. Add `details:true` for matching local C declarations,
  Doxygen comments and implementation locations. `relatedNim` examples
  are name matches, not proof of receiver type. If ownership is unknown,
  check the source with `orx_docs` before retaining or freeing a pointer.
- Use `orx_explain` with `cwd` (discover project) or explicit `iniFile`,
  `section` and optional `key` to trace literal values to files and lines. Check `problems` and
  follow section references. Verify dynamic values separately at runtime.

- Trace each object's `orx_graph` using `cwd` (or `iniFile`) and `section`.
  Compare both parts' SelfFlags against the opposite CheckMask; matching
  masks alone don't prove runtime contact. Check `defined:false` links.
- Before renaming an ORX section, use `orx_references` with `cwd` (or `iniFile`),
  `nimDir` and `target` for literal creation calls. Use `kind: asset` for
  exact texture/audio names. Check truncated results, heuristic links and
  dynamic Nim construction separately.

## Live debugging (optional niffler-orx bridge)

- Start from `orx_project {"cwd": project}` and use returned entry/profile data.
- To start a game in a live session, use `orx_launch` with profile `game`
  (cwd, executable, args) or a named `.niffler/orx.json` profile (optional build:true).
  Check startup output with `process_poll` and stop only the returned ID with
  `process_kill`. Use `readyMs` or `orx_ready` and pass `launchId` to subsequent
  scenarios to avoid mutating a stale game. `seed`/`port` are passed as
  environment variables and echoed by the bridge so a launch can be pinned to
  a specific port; `step` drives fixed-delta simulation only when the game
  calls `advanceTime()` from its update callback. Manual launches can check cwd.
- Inspect `orx_live {"view":"actions"}` for game-defined parameters. Use
  approved `action` steps with exact `params`. Inspect failure `evidence`
  before retrying. `screenshotOnFailure` is opt-in and reports a game path,
  not a trusted artifact.
- Discover `orx_live` and `orx_eval`. Start with `orx_live {"view":"status"}`;
  verify engine version and cwd before changing anything. No bridge? Use
  static tools or see the plugin README for private debug setup.
- For games embedding the Nim bridge, use `orx_live {"view":"watches"}`
  with optional name-prefix `filter` to inspect registered gameplay values.
  The standalone plugin has no access to private Nim state.
- Filter `objects` by name, then `section` by exact config name; follow
  `parent`. Literal values preserve commands and lists. Check `commands`
  by prefix before calling unfamiliar console APIs. Use `logs` with the
  previous `lastSeq` as `since` to isolate the effect of one change.
- Use `orx_config_diff` with `iniFile` and `section` before and after an
  edit. It compares own literal keys and the direct parent, not inherited
  values or existing object state. Follow the parent separately. Check
  `problems` before treating a difference as a runtime override.
- Capture transient events with `orx_trace {"action":"on"}` then
  `orx_live {"view":"trace","action":"read","since":0,"generation":G,"type":"physics"}`.
  Loop using `nextSeq` and same generation; respect `reset` and `gap`.
  Summarize a trace with `orx_timeline` (per-object first/last frame,
  counts and events; contacts appear on both sides). `orx_trace
  {"action":"measure"}` compares ping latency with capture off vs on and
  resets the ring; it is a rough estimate, not a benchmark. For embedded
  builds, pass `watches` with exact names to `orx_trace` on and inspect
  `orx_timeline.timeline` for sampled changes in event order.
  Use `orx_trace off` when done to avoid callback overhead. Only Nim bridge
  supports trace; no raw pointers are returned.
- `orx_profile` reports frame-time percentiles and structure counts from the
  bridge tick; pass `reset:true` for a warm-up sample and `markers:true` for
  ORX's own per-subsystem timings and memory usage (debug/profiler builds).
- `orx_visual` also builds contact sheets (`action:"sheet"`, `frames` of
  local names) and geometry overlays (`action:"capture"` with
  `overlay:{viewports,bounds,labels}`, or `action:"overlay"` on a saved
  screenshot). `drawn` counts painted marks; check it is non-zero.
- `orx_visual` capture writes a checked PNG and metadata in the game cwd.
  Compare local images with `action:"compare"`, `baseline`, `actual` and
  optional `mask`, `tolerance`, `maxChanged`. Check `passed`, not only `ok`.
- For short checks, prefer `orx_scenario` with `eval`, `assert` or
  `assertObject` and `assertLogs`. Confirm state and side effects explicitly;
  it stops on failure and has no rollback. Use live watches only where the
  game registers them. Scenario `press`/`release`/`tap` use ORX action names
  (e.g. `MoveLeft`), not key names. Hold only after observing the expected
  state; failed assertions still release owned actions on a Nim bridge.
  Confirm release via watches or motion. This is real-time input, not
  deterministic frame stepping.
- `orx_eval` requires approval. Prefer one small experiment, e.g.
  `{"commands":["Object.Create Bullet","Object.SetPosition ^ (1, 2, 0)"]}`.
  Reinspect state rather than retrying blindly. `Config.SetValue` is in
  memory and may affect only new instances; persist fixes in project files
  and run `orx_ini_validate`. `Screenshot.Capture` returns a filename; read
  the expected PNG relative to status.cwd after the next frame.

Two layers, one mental model: **ORX** is the data-driven C engine (config
drives behavior), **norx** is the Nim wrapper you actually call. Game
code uses both constantly — this skill covers both, deep. ORX fails
silently on config mistakes, so semantics matter: look things up before
guessing.

## Lookup order (use the `orx_docs` tool)

1. **Local source first** — version-matched to the installed engine:
   - `$NORX_DIR/src` — the norx wrapper (the *actual* API surface your
     code calls; `wrapper.nim` holds every imported C function).
   - `$NORX_DIR/orx/code/include` + `code/src` — ORX headers and C
     source (config semantics live here: `orxConfig`, `orxInput`,
     `orxPhysics`, `orxClock`, ...).
   - `$NORX_DIR/orx/code/plugins` — plugins incl. physics (LiquidFun).
   - `$NORX_DIR/orx/code/demo` + `$NORX_DIR/orx/tutorial` — working
     example and tutorial code.
   - `$NORX_DIR/orx/doc/html` — local doxygen (18MB), incl.
     `*_source.html` full source pages.
2. **DokuWiki** — `https://orx-project.org/wiki/` (the old GitHub wiki
   is dead). Key sections: config reference `en/orx/config/main` +
   `en/orx/config/settings_structure/` (e.g. .../orxbody for physics),
   syntax `en/orx/config/syntax` (inheritance, `#` lists, `"..."`
   block literals, `@include@`, `a ~ b` ranges), guides
   `en/guides/beginners/` (physics, fx, input_controls,
   exploding_monsters, jelly_monsters, survival, timeline_tracks),
   tutorials `en/tutorials/main`, examples `en/examples/main`.
   Pages export clean raw text via `?do=export_raw` (the tool caches
   under `~/.cache/orx-docs/`).
3. **Doxygen** — covered by local `doc/html`; consult online doxygen
   only if the local build is stale.

## ORX mental model

- **Everything is an object**, created from a config section
  (`[Player]` with `Graphic`, `Body`, `Scale`, `AnimationSet`,
  `Color`, `FX`, ...). Sections are object templates; references
  between sections are inheritance.
- **Physics**: `Body = X` → `[XBody]` with `PartList` (list separator
  `#`); each part is `box`/`sphere` with `SelfFlags` (your bit) and
  `CheckMask` (what you collide with); sensors are `Solid = false`.
  `[Physics] Gravity` + `DimensionRatio` (one common game sets 1 px = 1 world
  unit, ratio 0.01); per-body `CustomGravity` (classic BD heroes use
  `(0,0,0)`).
- **FX**: named tracks with `SlotList` slots animating scale/color/
  position over time; `KeepLooping`/`DoNotCache`; applied via
  `FX = ...` in config or `addFX("Track")` at runtime.
- **Animations**: `AnimationSet` → set section with `StartAnimList` +
  per-anim sections (own Texture/KeyDuration); frames from strips;
  `Pivot`; transitions (`Dig-> = .Idle`).
- **Input**: `[Input] SetList` → action sets; `KEY_`/`JOY_` bindings;
  joystick IDs 1..4 encoded in names (`JOY_LEFT_1`); analog axes are
  actions with values in -1..1 (`getValue`); `isActive`,
  `hasBeenActivated`.
- **Clocks**: core clock runs at display frequency with a dt clamp;
  `clockRegister` handlers run per tick with priority; modifiers
  (`CLOCK_MODIFIER_MULTIPLY`) pause/scale time; fixed-step game logic
  needs its own clock or accumulator.
- **Viewports/cameras**: `[MainViewport] Camera = ...` + frustum;
  screen-space HUD via `ParentCamera = true` objects.

## Config facts (hard-won)

- `#` is the LIST separator; `"..."` starts a BLOCK literal;
  `@file@` includes another config file; `a ~ b` is a random range.
- Text objects need `Graphic = @` AND `Text = @` plus `Font = ...`
  and `Locale = false`.
- The config file is chosen on the command line (`-c file.ini`, long form
  `--config`), not by the executable's name. Pin it in `.niffler/orx.json`
  `profiles.<name>.args` for launch and tests.
- Full-size dynamic bodies jam in a lattice of static cell bodies; a common
  fix is making dynamic entities slightly smaller than a cell.
- Box2D bodies must never be deleted inside contact callbacks: contact
  events arrive during physics steps. Queue them and drain once per
  frame; keep a same-frame tombstone set for destroyed objects.

## The norx wrapper

### Module map (`import norx`)

- `objects.nim` — `objectCreateFromConfig`, `get/setPosition`,
  `getWorldPosition`, `get/setSpeed`, `addSound`, `addFX`,
  `setCurrentAnim`, `enable`, `objectDelete`, `getName`.
- `input.nim` — `isActive`, `getValue`, `hasBeenActivated`,
  `getBinding` (slots for multi-controller checks).
- `display.nim` — `viewportCreateFromConfig`, camera access.
- `config.nim` — `pushSection`/`popSection`, `getS32`/`getFloat`/
  `getString`, `hasSection`.
- `sounds.nim` — `soundCreateFromConfig`, `soundDelete`.
- clock — `clockGet(CLOCK_KZ_CORE)`, `clockRegister`, `setModifier`,
  `unregister`.
- events — `addHandler`/`removeHandler`, `eventSendShort`,
  `EVENT_TYPE_*` (e.g. `EVENT_TYPE_PHYSICS`).
- `vector.nim` — `newVector`; `orxVECTOR` is a value type (fX/fY/fZ).
- `basics.nim` — `orxU32`/`orxENUM`/`orxBOOL` casts, `STATUS_*`,
  `.isSuccess`/`.isFailure`.
- `joystick.nim` — button/axis enums; per-controller ID encoding.

### Usage patterns

- Create objects from config, `setPosition` at spawn, keep the `ptr
  orxOBJECT`; check `nil` after creation — config errors are silent,
  a nil object is the only symptom.
- Test `orxSTATUS` results with `isSuccess`/`isFailure`; log failures
  (config typos surface here).
- `addSound("Section")` attaches a positional sound to an object;
  `addFX("Track")` runs an FX; rate-limit feedback sounds by a world
  clock (thuds/clinks).
- Animations: `setCurrentAnim(name)`; names must match config anim
  sections.
- Events: `addHandler(EVENT_TYPE_PHYSICS, cb)`; callbacks must be
  `{.cdecl.}`; payload via `cast[ptr X](event.pstPayload)`.
- Config reads: `pushSection("Game")` … `getS32("Lives")` …
  `popSection()` (use `defer`).
- Contact events: record `{first, second, position}` pairs and
  process after the physics step — never mutate bodies in the
  callback.

### Wrapper pitfalls (game-code level)

- `import norx`, never `wrapper` (that is the raw importc surface).
- Nim strings passed to `cstring` params must stay alive for the call;
  don't keep `cstring`s returned by ORX beyond their object's life.
- ORX owns object memory: never free; treat `objectDelete`d pointers
  as dangling (tombstone sets protect same-frame use).
- Callbacks must be `{.cdecl.}`; pass state via the context pointer.
- Cast enum ords with `.orxU32`/`.orxENUM` when crossing the boundary.
- `getWorldPosition` returns a copy — mutate it, `setPosition` it
  back; never hold pointers into engine-owned vectors.
- `setPosition` failure usually means a config problem; add a startup
  object-creation check to catch it early.
- Exact signatures: grep `wrapper.nim`; semantics: the ORX header
  (`orx_<module>.h`); both via the `orx_docs` tool.

## Tools

- `orx_docs` (global) — local source + wiki + doxygen lookup.
- `orx_ini_validate` (global) — lints ORX config references and
  level tables without launching the game.
- `norx_test` (norx repo) — wrapper tests; only when working *on*
  the wrapper.

## Version alignment

- `NORX_DIR` env (default `~/tankfeud/norx`): wrapper + `orx/`
  submodule pinned to ORX 1.17. Game `config.nims` files link
  `orx/code/lib/dynamic` via rpath.
- If online docs disagree with behavior, trust the local source —
  it matches the exact pinned version.

## Maintainer work

Changing the wrapper itself (Futhark regeneration, annotation checks,
wrapper tests/samples) is covered by the `norx-dev` skill, loaded when
working in the norx repository (`~/tankfeud/norx/.pi/skills/norx-dev/`).
