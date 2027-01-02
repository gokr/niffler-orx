# niffler-orx

ORX 1.17 / Norx (Nim) game-development companion plugin for Niffler.

It knows nothing about any particular game: everything it needs comes from
the project on disk (an entry INI, asset directories, an optional
`.niffler/orx.json` descriptor) and from a running debug game. ORX config is
data-driven and fails **silently** when a section is missing or a key is
mistyped, and the norx wrapper is generated from the C headers — so the
answer to "does X behave like this?" is in the local engine tree, not in a
guess.

## What this plugin offers

- **Static project intelligence** — finds the project root, entry INI,
  asset directories and engine SDKs without executing project code, then
  explains config inheritance, traces object/physics/asset dependencies,
  finds references and validates sections, animations and assets.
- **Engine and binding lookup** — version-matched ORX/Norx documentation,
  C↔Nim symbol mapping, implementation locations and examples, from the
  local engine tree and the ORX wiki.
- **Live debugging of a running game** — inspect status, objects, literal
  config, commands, logs and watches over a local authenticated bridge,
  and run approved console batches or screenshots.
- **Managed launches** — start a prebuilt game or a named profile from
  `.niffler/orx.json` through Niffler's approved background bash, with
  identity checks, pinned seed and port, and Niffler's process tools for
  logs and cleanup.
- **Reproducible scenarios** — bounded, approval-gated action scripts with
  assertions, fixed-step simulation on instrumented games, and automatic
  failure evidence (logs, watches, objects, optional screenshot).
- **Game-owned instrumentation** — typed debug actions and named watches
  compiled in only under `when defined(niffler)`; no bridge import in
  ordinary builds and no arbitrary code evaluation.
- **Runtime event tracing** — an opt-in bounded ring of object, physics,
  animation, sound, config, input and clock events, plus a compact
  per-object timeline and changes to selected game watches.
- **Visual checks** — collect a screenshot as a PNG with metadata, compare two
  images offline (mask, tolerances, diff preview), tile frames into a contact
  sheet, or redraw a screenshot with ORX physics/bounds/viewport overlays.
- **Profiling** — sample frame-time percentiles, recent frame times and live
  structure counts from a running instrumented game.
- **Examples/host support stays outside the component** — the `orx` component
  contains no game-specific code. `examples/rockrun/` shows how an existing
  ORX game adopts the generic tools through data files (a `.niffler/orx.json`
  descriptor, optional debug actions and watches) and its own scripts.

## Components

- `orx` — tools:
  - **`orx_docs`** — version-matched engine lookup. Ripgreps the local
    norx wrapper (`$NORX_DIR/src`), ORX headers/source/plugins,
    demo/tutorial code and the local doxygen HTML, and searches the ORX
    DokuWiki (cached under `~/.cache/orx-docs`; fetch a page fully with
    `page=en/orx/config/main`).
  - **`orx_ini_validate`** — lints an ORX config tree against ORX itself:
    every `Body`/`PartList`/`Graphic`/`AnimationSet` (including
    per-animation mapping and transitions)/`FX`/`Font`/`Camera` reference
    resolves, sound/music/texture files exist, and ORX animation-set
    conventions hold. Config parser warnings and unsupported constructs from
    the shared index are included in the report. Game-specific rules are not
    built in; add them in your own project (see
    `examples/rockrun/levels.nim` for one such validator).
  - **`orx_explain`** — trace literal config values to files and lines, including
    relative includes (and `[Resource] Config` storages), explicit section
    parents and the implicit `Config.DefaultParent`, section clears (`![S]`),
    block values, list continuation, random ranges (`a ~ b`) and local `@`
    inheritance (`@`, `@Key`, `@Section`, `@Section.Key`, `@.Key` are resolved
    to their literal target). Example:
    `{"iniFile":"data/config/game.ini","section":"Player","key":"Body"}`.
    Conditional includes (`@cond?file@`) and command lines are listed under
    `unsupported` and never executed; a list continuation that swallows a
    following section header is reported in `warnings`. Verified against
    ORX 1.17-dev raw values.
  - **`orx_graph`** — trace effective section dependencies and literal assets
    breadth-first, including physics masks with source locations. Example:
    `{"iniFile":"data/config/game.ini","section":"Player","depth":3}`.
    Parent edges are shown but not expanded: inherited values are already
    present and overridden parent dependencies should not reappear.
  - **`orx_references`** — find direct users of an exact section or asset.
    Try `{"target":"Player","nimDir":"src"}` or
    `{"target":"idle.png","kind":"asset"}` in a discovered project.
    Both tools use known keys, not arbitrary strings or dynamic expressions.
    Animation links and optional single-line literal `*CreateFromConfig` matches
    are heuristic. `owner` identifies the defining section; `source` is the
    effective user. Check `problems` and `truncated` before drawing conclusions.
    The default limit is 80 results (max 300); narrow `nimDir` if the scan
    reaches 500 files, 10,000 entries or a file larger than 2 MB.
  - **`norx_api`** — map a generated Nim procedure to its C imports or vice
    versa. Try `{"symbol":"setPosition"}` for overloads, or
    `{"symbol":"orxObject_SetPosition","details":true}` for the object's
    declaration, header Doxygen, implementation location and possible Nim
    helpers and sample calls. `relatedNim` is name-based, not type-checked.
    `ownership` is a header quote when recognized, otherwise `unknown`.
    Callback, enum and flag names such as `orxEVENT_HANDLER` and
    `orxEVENT_TYPE_PHYSICS` return `definition` rather than proc overloads.
  - **`orx_config_diff`** — compare one section's own literal keys and parent
    on disk with the running game. Requires the bundled bridge. Reports
    `changed`, `diskOnly`, `liveOnly`, parent differences and missing sections.
    Compare inherited sections separately. A difference does not establish
    the cause; check static parser `problems` and the game's startup config.
  - **`orx_project`** — describe the discovered project root, entry INI,
    asset directories, profile names and SDK locations without executing
    anything.
  - **`orx_launch`** — launch `profile:"game"` with an explicit executable,
    or a named profile from `.niffler/orx.json` (optionally `build:true`
    runs its literal build argv first). Dispatch goes through the live
    session's background bash for approval and sandboxing. Use `process_poll`
    and `process_kill` with the returned ID. A process ID is not a readiness
    signal: use `readyMs` or `orx_ready` before interaction. Optional
    `seed` and `port` are passed to the game as `NIFFLER_ORX_SEED` and
    `NIFFLER_ORX_PORT` (also settable per profile); keep them out of `args`. Put game-specific flags such as
    `-c test.ini` in the profile's `args` array. Linux/GNU `timeout` bounds the run (1–3600 seconds, default 300,
    excluding build); don't daemonize or pass secrets in arguments.

  - **`orx_ready`** — verify two advancing frames on one connection and
    match the launch ID or absolute working directory. Optional exact
    `version`, `seed` and `port`.
  - **`orx_scenario`** — approval-gated ordered actions and checks against a
    running game: `action`, `eval`, `wait`, `waitFrames`, `step`, `press`,
    `release`, `tap`, `assert`
    (watch), `assertObject`, `waitFor` and `assertLogs`. At most 32 steps
    and 30s total wait; fails fast with actual and expected values. Game changes
    are not rolled back. On Nim bridges, inputs are confined
    to the scenario connection and reset on completion, failure or disconnect;
    other connections cannot take or release the same held action. `tap`
    waits between press and release; release does not stop the game or clear
    other state. Reset takes effect on the next input update. Direct Input.*
    mutation via `eval` is rejected in scenarios; use individual `orx_eval`
    if deliberately changing bindings. The C fallback does not support input
    steps or watches. `waitFrames` waits for engine frames. `step` drives
    fixed timesteps on an instrumented game (`advanceTime`), then restores
    normal time when the scenario ends. Embedded games can watch `game.` state, while the plugin
    compares objects via `assertObject`. Example:
    `{"steps":[{"do":"press","name":"MoveLeft"},{"do":"wait","ms":200},{"do":"release","name":"MoveLeft"}]}`.
  - **`orx_live`** — inspect a running game: status, objects, literal config,
    console prototypes, recent logs and sampled events (`view:"trace"`, with
    `action:"read"`, `since`, `generation` and optional `type`).
  - **`orx_trace`** — turn bounded engine event capture on/off, clear it,
    or `measure` the round-trip cost with capture off vs on (it restores the
    previous state, and reports a rough local bridge-latency comparison, not
    a benchmark). Nim bridge only. Records up to 1024 events across object,
    physics contact, animation, sound, config reload, input and clock events.
    Each entry has frame/time/type/event and available scalar GUIDs, names
    and contact position; pointers are not retained. `read` returns a page
    and cursor metadata (`gap` if overwritten, `reset:true` if generation
    changed, `nextSeq` to continue). Sound packet events, which can run on
    worker threads, are excluded. Call `clear` or `on` after `off`; pass
    the latest generation on reads. Capture uses a global ORX event handler
    per type; avoid conflicting instrumentation and measure overhead before
    judging performance. Example:
    `orx_trace {"action":"on"}`, then `orx_live {"view":"trace","action":"read","since":0,"generation":1}`.
  - **`orx_timeline`** — summarize the trace ring as a per-object timeline
    (first/last frame, event counts, up to 40 events per GUID, names from
    object events and physics contact details). Contacts are recorded on
    both sides. A separate chronological `timeline` includes global events
    and sampled watch changes. Enable capture with `orx_trace` first.
  - **`orx_visual`** — capture, compare, sheet or overlay. Always writes PNG
    and JSON artifacts and requires approval.
  - **`orx_profile`** — frame-time percentiles, fps, recent frame times and
    live structure counts from a running game (Nim bridge).
  - **`orx_eval`** — approval-gated console command batches, including
    config edits, spawning and screenshots.
  - `selftest` — reports discovered SDK locations; `deep: true` also
    validates the given project. Neither requires a running game.

### Examples: wiring up an existing game

`examples/rockrun/` is a worked example, not part of the component. It shows
a real ORX game adopting the generic tools with no change to this plugin's
code: a `.niffler/orx.json` descriptor (`examples/rockrun/orx.json`), optional
debug watches and actions (`niffler_watches.nim`), a project-specific level
validator (`levels.nim`), and its own staging scripts. Nothing under `orx/` or
`bridge/` refers to it.

Copy the descriptor into your own repo as `.niffler/orx.json` and add watches
or actions in your game code under `when defined(niffler)`. Static tools
(`orx_project`, `orx_explain`, `orx_graph`, `orx_references`,
`orx_ini_validate`, `orx_config_diff`, `norx_api`) need no descriptor at all
when the project already has a discoverable entry INI.

### Project and SDK discovery

Tools accept `cwd` and discover the entry INI and nearest `.git` project root
without running project code. Add optional `.niffler/orx.json` markers:

```json
{
  "name": "demo",
  "config": "data/demo.ini",
  "executable": "./demo",
  "build": ["nim", "c", "-o:demo", "src/demo.nim"],
  "assets": {"texture": ["art"], "font": ["fonts"], "sound": ["audio"]},
  "profiles": {"debug": {"executable": "./demo", "args": ["-c", "test.ini"]}}
}
```

`orx_project` reports what was found; `orx_ini_validate`, explain, graph and
diff accept `cwd` or `iniFile`. Discovery stops at `.git`, rejects ambiguous
entry INIs, and never executes build commands during static queries. Assets
default to `data/<group>`, `assets/<group>`, `<group>` and the INI directory;
texture checks also use configured fonts. Engine-tagged assets (`@`, `%`, `$`,
`orx:`), ORX's built-in `pixel` texture and local paths are distinguished.
Indirect asset names can produce a warning, not a hard error. A `Texture` name
without a file extension may be registered by game code; verify at runtime.

SDK lookup: explicit `norxDir`/`orxDir`, then project marker, then `NORX_DIR`/`ORX`,
then a nearby or vendored `norx.nimble`, then a unique Norx package in
`NIMBLE_DIR`. Flat package layouts containing `wrapper.nim` directly are
supported. Absolute engine location is never guessed. `orx_docs` can search
the C engine even without a Norx wrapper.

## Optional live debugging

Niffler speaks TCP directly from Nim. No Python or MCP server required.
The game-side bridge is also Nim. It can be linked into a Norx game or
loaded as an ORX user plugin in a non-Nim game. Both modes share the same
nonblocking loopback transport and clock callback. The wire protocol and
retained C fallback in `bridge/` are adapted from
[loki666/orx-mcp 33b2685](https://github.com/loki666/orx-mcp/tree/33b2685606aaa5f866b06e3454cf9386f4f3d93d/plugin)
under the [zlib license](bridge/LICENSE). It runs commands on the core clock.
This variant binds only to IPv4 loopback, omits connection chatter, and adds
`RAWKEYS` for literal config reads without evaluating commands. Stock upstream
bridges lack `section` and `watches`; game watches require embedding.

### Loadable plugin (Linux)

Build using Nim 2, the matching discovered Norx bindings (`NORX_DIR` or a
project-local package) and the **same dynamic ORX library** your game uses:

```sh
bash bridge/build.sh var/bridge-nim debug   # or profile / release
```

This produces `var/bridge-nim/orxMCPBridged.so` for debug. No C shim is
required. To build the older C fallback instead, use:

```sh
cmake -S bridge -B var/bridge -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DORX_ROOT="/path/to/orx/code"
cmake --build var/bridge
```

Copy the matching module (`orxMCPBridged.so` for debug, `p` suffix for
profile, no suffix for release on Linux) to the game's working directory.
In a **private development-only** INI, use an object created once at startup
(replace `Scene` as needed):

```ini
[Scene]
ChildList += MCPBridgeLoader
[MCPBridgeLoader]
OnCreate = Command.LoadPlugin ./orxMCPBridge
[MCPBridge]
Port = 4747
Token = REPLACE_WITH_RANDOM_HEX
[Screenshot]
Extension = png
```

Use a random token (e.g. `openssl rand -hex 32`); supply the same value as
`ORX_MCP_TOKEN` in the Niffler component environment before launch. Set
`ORX_MCP_PORT` if not 4747. Never commit the token or ship the bridge.
The Nim bridge refuses to start without a token. The C fallback does not:
without one any local process can issue arbitrary commands and write files.
Niffler approvals apply only to calls via Niffler. Scenario inputs use ORX
permanent external values for the action name and release with `resetValue`;
this cannot guarantee release after the game process crashes or hangs. Verify
the correct input set is selected first. Physical input may still be active
while a tool value overrides it. The Nim server handles
up to four clients, one request per client per frame, and drops idle
connections after 30 seconds. Both bridges use ORX's global log callback;
don't combine them with another callback owner.

### Embedded Norx game (Linux)

Use `-d:niffler --path:/path/to/niffler-orx/bridge` on a development build.
Keep `[MCPBridge]` and `[Screenshot]` as above, but omit the plugin loader.
Add these calls at the indicated points in your game (see `tests/embedded.nim`):

```nim
# Module scope
when defined(niffler): import nifflerbridge

# Inside the game's ORX initialization callback, after state is ready
when defined(niffler):
  if initNiffler() == STATUS_FAILURE: return STATUS_FAILURE
  watch("game.score", gs.score)
  watch("game.phase", $gs.phase)

# Inside the game's exit callback, before destroying watched state
when defined(niffler): stopNiffler()
```

`orx_live {"view":"watches","filter":"game."}` reads only registered
expressions with that prefix on the main thread. Use cheap, side-effect-free,
JSON-compatible values. Never expose secrets. Call `unwatch("game.score")`
before its referenced state goes away; shutdown clears all registrations.
No code is evaluated from the watch request. Omit the build flag in production.

### Seeded, port-controlled and fixed-step runs

`orx_launch` accepts `seed` (0..2147483647) and `port` (1..65535) either as
tool arguments or as profile defaults in `.niffler/orx.json`. Both are passed
as environment variables, never spliced into argv. The port selects the
loopback endpoint. `PING` echoes the supplied seed, not proof the game used
it: expose the applied seed in a watch if replay depends on it.

Deterministic stepping is opt-in and needs a game-side hook. In the update
callback, replace the clock delta with the bridge's:

```nim
when defined(niffler):
  let deltaTime = advanceTime(clockInfo.fDT.float32)
else:
  let deltaTime = clockInfo.fDT.float32
```

This gates only game logic using that delta, not independent engine physics.
While stepping is enabled and no steps are queued this returns 0; each queued step advances exactly `dt` seconds (default 1/60,
max 0.1). Scenario steps `{"do":"step","frames":N,"dt":0.02}` request frames
and wait for completion; `{"do":"waitFrames","frames":N}` just observes
engine frames. A game that ignores the hook fails the step with a clear
message rather than hanging. ORX `Clock.Update` is never called: it takes the
global update lock and runs every clock callback.

### Verified launches, actions and failure evidence

`orx_launch` passes a fresh `NIFFLER_ORX_LAUNCH_ID` to the game, not the
build. With `readyMs` (1–30000, default off), it waits for the matching Nim
bridge, profile run directory and an advancing frame. A timeout does **not**
stop the process. Keep the process ID for `process_poll` / `process_kill`.
For a slow build, call `orx_ready` separately with the returned `launchId`.
Manually started games and older bridges can be checked with `cwd` instead;
that alone cannot distinguish multiple runs from the same directory. The
launch ID is a correlation tag, not a credential. Keep token authentication.

Pass `launchId` to `orx_scenario`, `orx_live` or `orx_eval` to check the
connection again before use. Frame advancement does not mean a level has
loaded: use a `waitFor` step for game-specific readiness.

Embedded games can register named debug actions in their init callback:

```nim
registerAction("level.load", %*{"index":"integer"}, proc(args: JsonNode): JsonNode =
  let index = args["index"].getInt
  if index notin 0..<levelCount: return %*{"ok":false,"error":"Invalid level"}
  loadLevel(index)
  %*{"ok":true})
```

Import `std/json`. All declared parameters are required; accepted types are
`integer`, `number`, `boolean`, `string`. Extra keys are rejected. Validate
ranges and game state in the handler. Keep it short: handlers run on the game
thread. `unregisterAction(name)` removes one; shutdown removes all. Discover
signatures with `orx_live {"view":"actions"}`. Invoke only via approved
scenario steps, e.g.:

```json
{"steps":[{"do":"action","name":"level.load","params":{"index":0}},
          {"do":"waitFor","name":"game.phase","value":"playing","timeoutMs":8000}]}
```

Failed steps collect up to 12 recent log entries since scenario start, 24
watches and 12 objects after input cleanup, on a best-effort basis. Optional
`screenshotOnFailure:true` requests a game-side file. `screenshotReported`
is an unverified filename, not a collected artifact. Never follow it blindly.

### Trace a game value alongside engine events

Rebuild the Nim bridge for watch sampling. Select up to eight exact names
from `orx_live {"view":"watches"}`. For example, if the game exposes `mode`:

```text
orx_trace {"action":"on","watches":["mode"]}
# Exercise the game, then stop capture before reviewing the ring.
orx_trace {"action":"off"}
orx_timeline {"since":0}
```

The bridge snapshots a baseline, then samples once per bridge tick after
processing requests. Only changes enter the ring, with `change.name`,
`before` and `after`. Intermediate changes within a tick may be missed.
Keep getters cheap and values small (512 JSON bytes each). An unavailable
or oversized value stops sampling and capture. Plain `on` deselects watches.
`orx_live` trace reads accept `type:"watch"`. The `timeline` array shows up
to 80 records in sequence order. Object filters retain global watch changes
without attributing them to a GUID. Continue with `since: nextSeq` and the
returned generation; inspect `gap`, `reset` and `traceId` before joining reads.

`measure` resets the ring and refuses active watch sampling. For a repeatable
load test use `BRIDGE_MODE=embedded bash tests/smoke.sh`: it alternates capture
off/on around 64 create/delete pairs in a disposable game, discards warmup
and reports median time inside the game, excluding bridge round trips.

### Capture and compare images

`orx_visual` uses Python 3 and Pillow (tested with 10.2) on Linux. Only this
feature and its tests require Pillow. Use the approved game workspace as
`cwd`; for capture it must match the bridge directory. Also pass `launchId`
when available. Configure ORX to save screenshots directly there.

```text
orx_visual {"action":"capture","cwd":"."}
orx_visual {"action":"compare","cwd":".","baseline":"before.png","actual":"after.png","mask":"ignore.png","tolerance":3,"maxChanged":20}
```

Use the returned `image` filenames as `baseline` and `actual`. Capture requests
one screenshot, waits for a fresh decodable image, then writes a new PNG and
JSON sidecar. Metadata includes the full framebuffer rectangle, request frame
and, on the updated Nim bridge, the frame of the capture command. It does not
identify individual cameras or guarantee when the GPU finished rendering.
The original game file is untouched. Only local PNG/TGA filenames are accepted;
no subdirectories, links or special files. Limit: 64 MiB and 12 MP per input.

Comparison needs no game. Images must match in size. Nonblack pixels of the
optional mask are ignored. A pixel counts if its largest absolute RGB channel
difference exceeds `tolerance` (0–255; alpha ignored). `ok` means the tool ran;
`passed` means `changed <= maxChanged`. Both thresholds default to zero.
The output PNG previews changed pixels in white on black, up to 640×480.
Run `python3 -B tests/images.py` for offline checks.

### Overlays, contact sheets and frame-time profiling

`orx_visual` has four actions, all writing a PNG plus a JSON sidecar in `cwd`:

| Action | What it does |
|---|---|
| `capture` | Fresh screenshot. Optional `overlay: {viewports, bounds, labels}` draws ORX geometry onto a copy. |
| `compare` | Offline diff of two local images with `mask`, `tolerance`, `maxChanged`. |
| `sheet` | Tile 1–64 local images row-major (`columns`, `labels`) into one contact sheet. |
| `overlay` | Redraw an existing local screenshot with live ORX geometry (`viewports`, `bounds`, `labels`). |

Overlay geometry comes from ORX itself: object bounding boxes, body part shapes
(box/sphere/mesh/edge from the body part definitions, scaled the way the
physics plugin scales them) and viewport boxes plus camera markers. Screen
positions are projected with `orxRender_GetScreenPosition` for each enabled
viewport, so no camera transform is guessed. Anything ORX does not expose —
edge/chain shapes beyond two vertices, or objects without a body — is reported
as `unsupported` or omitted rather than invented. `drawn` counts the marks
actually painted; the source screenshot is never modified.

`orx_profile` samples the interval between bridge ticks on the game thread and
reports `p50Ms`, `p95Ms`, `p99Ms`, `minMs`, `maxMs`, `meanMs`, `fps`, the last
20 frame times, live structure counts (objects, bodies, viewports, cameras),
and ORX's own memory usage per `orxMEMORY_TYPE` (`extra.memory`: count,
peakCount, size, peakSize, operations). `reset:true` clears the window first —
useful for a warm-up sample.

`markers:true` adds `extra.markers`, the top ORX profiler subsystems for the
last profiled frame on the current thread (name, milliseconds, push count) —
`orxRender_RenderAll`, `orxDisplay_Swap`, `orxPhysics_Update` and friends. Both
extras come from ORX's profiler build; the bridge resolves them with `dynlib`
at call time, so a build that lacks them simply omits the field instead of
failing. Frame times are the bridge tick interval, so they include the game's
own work only indirectly; treat them as frame pacing, not a CPU profile.

`orx_live {"view":"geometry"}` and `{"view":"profile"}` expose the same data
directly; `{"view":"profile"}` always resets the window.

### Using the tools

Look for `[MCPBridge] Listening` in the game log. Example tool arguments:

```text
orx_live {"view":"status"}
orx_live {"view":"objects","filter":"Player","limit":10}
orx_live {"view":"sections","filter":"Player"}
orx_live {"view":"section","filter":"Player"}
orx_config_diff {"iniFile":"data/config/game.ini","section":"Player"}
orx_live {"view":"commands","filter":"Object."}
orx_live {"view":"logs","since":0}
orx_eval {"commands":["Object.Create Bullet","Object.SetPosition ^ (1, 2, 0)","Screenshot.Capture"]}
```

Use `offset` for lists, `lastSeq` as the next log `since` (reset after
restart). Logs show the newest `limit` matches. `^` accepts only a preceding
hex GUID. Batches stop on evaluation errors, not false return values; they
are neither atomic nor retried. Inspect state after a timeout. Capture returns
an untrusted filename, not image bytes. Prefer `orx_visual` for collection.

Linux smoke tests with a display and debug ORX: `bash tests/smoke.sh`
(Nim plugin), `BRIDGE_MODE=embedded bash tests/smoke.sh` (Norx watches),
or `BRIDGE_MODE=c bash tests/smoke.sh` (legacy fallback).
For offline launch validation run `nim c -r -o:var/launch tests/launch.nim`.
For component registration and CLI checks run `bash tests/smoke.sh --harness`.
It builds its own component binary. Requires jq, a local Norx wrapper and a
built Niffler checkout at `$NIF_ROOT` (default `~/git/nifflerprod`). This
starts a temporary Niffler core with its own store and random-port bus;
it does not update the installed plugin or exercise interactive approvals.
Set `ORX` to the engine `code` directory or `NORX_DIR` to the Norx root.

## A worked example: Rockrun on Linux

`examples/rockrun/` stages a disposable copy of the open-source Rockrun game
with the generic bridge, without editing that checkout. Run
`bash examples/rockrun/stage.sh` for a playable debug session, or pass `test`
or `test_mp` for Rockrun's scripted startup checks. `BRIDGE_MODE=c` uses the
legacy C bridge instead of the Nim plugin. `BRIDGE_MODE=embedded` additionally
compiles the game with `-d:niffler` and injects
`examples/rockrun/niffler_watches.nim`, which enables
`orx_live {"view":"watches"}` (phase, score, cave, gem quota, timer, lives,
animation, per-player status and position) and `orx_live {"view":"actions"}`.
It also exercises scenario `press`/`release`/`tap` and `step` without changing
the Rockrun checkout. For a real upstream integration, copy the module into
your `src/` and make the same calls in `init` (`initNiffler`,
`installRockrunWatches(reloadLevel, proc(): bool = net.netActive())`) and `exit` (`stopNiffler`), guarded by
`when defined(niffler)`.

Test the full pilot with `bash examples/rockrun/play.sh [startup] [play]`.
Set `ROCKRUN_DIR` (default `~/git/rockrun`) and `NORX_DIR` as needed. This
builds a debug game and matching bridge in a fresh `var/rockrun.*` directory,
copies data, and injects the loader into the private copy of `test.ini` only.
Close the game normally or use Ctrl-C. `ROCKRUN_TIMEOUT` defaults to 300s.
Logs and screenshots stay in the printed directory; delete it when done.

The launcher and component must share `XDG_RUNTIME_DIR` and `ORX_MCP_PORT`
(default 4747). The launcher creates a private, temporary token there and
removes it on exit. An explicit `ORX_MCP_TOKEN` on both sides overrides this.
Wait for the listening log and verify `orx_live` status.cwd before issuing
commands. After an unclean shutdown check no game is running before removing
a stale `$XDG_RUNTIME_DIR/niffler-orx-4747` directory.

## Skills

- `skills/orx-dev` — ORX config semantics + norx wrapper knowledge
  (physics bodies/parts/flags, FX tracks, animation sets, input bindings,
  clocks, viewports; wrapper pitfalls; lookup order). Engine-generic.

`examples/rockrun/skills/rockrun-dev` is the Rockrun-specific companion
skill (build/test loop, level generation, per-cave music). It lives with the
example, not in the shipped component skills, and is not installed with the
plugin; copy it into your project's `.agents/skills/` if you want it.

## Install

```bash
niffler plugin install gokr/niffler-orx
# Or from a committed local checkout:
niffler plugin install "file://$PWD"
```

A single-skill repo would install directly with `skill_install`; this
package ships the `orx` component plus the generic `orx-dev` skill, so install
it as a plugin.
