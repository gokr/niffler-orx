# ORX + Norx development roadmap

Goal: let Niffler explain a game, change it, exercise it, and verify the result with reproducible evidence. Keep static tools usable without a running game.

The `orx` component itself stays game-agnostic: anything game-specific lives in the game's own repo as data (`.niffler/orx.json`, watches, actions, project validators). `examples/rockrun/` is a worked example that lives beside the component and is not shipped as part of it, used for the first end-to-end loop; a second project (e.g. Tankfeud) and a synthetic C fixture catch project-specific assumptions. Checkboxes track implementation in this checkout, not deployment.

## Foundation — live bridge

- [x] Local Nim client and optional game-side ORX plugin. `orx_live` inspects status, objects, literal sections, command prototypes and logs. Approval-gated `orx_eval` runs ordered console batches, including config changes, input and screenshot capture.
- [x] Shared Linux Nim bridge with loadable ORX entry points and embedded Norx mode. `BRIDGE_MODE=nim|embedded|c` selects the smoke target; C remains a fallback. Commands run on the game clock. Nim mode requires authentication.
- [x] Linux smoke test (`bash tests/smoke.sh`) exercises a disposable dynamic debug game, authentication, non-evaluating config inspection, GUID chaining, failure handling and PNG capture.
- [x] Example Linux debug profile: `bash examples/rockrun/stage.sh [play|test|test_mp]` stages a private copy of that game with an authenticated bridge. Both scripted startup suites passed.
- [x] Static discovery and config validation tested across an unrelated project (Tankfeud) and a synthetic C ORX fixture too. `orx_ini_validate` checks ORX semantics only. Generic project markers and named launch profiles; all game-specific rules, watches and staging live under `examples/rockrun/` and are never referenced from `orx/` or `bridge/`.
- [ ] Verify embedded live connection and remote-instance use on Tankfeud, and document platform/build differences. Keep tokens out of results, keep the listener local and development-only. Never silently launch, mutate, or replay a failed batch.

Static tests: `nim c -r --hints:off -o:var/indexes tests/indexes.nim` (optionally append the Norx checkout and Rockrun main INI paths for local integration checks).

Dependency tests: `nim c -r --hints:off -o:var/dependencies tests/dependencies.nim` (optionally append the Rockrun root to exercise the real Player graph and Nim call sites).

## 1. Semantic configuration index — high priority

- [x] Share parsing between `orx_ini_validate` and `orx_explain`. Follow local includes, section inheritance, overrides and list appends. Show file, line and defining section for each effective key. Diagnose missing parents/includes and cycles. Never evaluate commands to answer a static query.
- [x] Handle default parents, conditional/resource-based includes, key indirection, clears, block values and random ranges. Compare fixtures against the matching engine's raw values. Report unsupported constructs rather than guessing. Modeled in `orx/iniindex.nim` and compared key-by-key against ORX 1.17-dev raw/effective values over 11 fixtures (all matching): explicit and `Config.DefaultParent` parents, `[S@]`/`[S@@]` parent removal, `! [S]` clears (including ORX deleting an empty unprotected section and keeping a protected one), block values with `""` quoting, literal `#` list continuation with swallowed-line warnings, `@` self/`@Key`/`@Section`/`@Section.Key`/`@.Key` indirection, `~` random ranges, `%` command lines and `@cond?file@` conditional includes reported under `unsupported`. Rockrun (203 sections, 2 files) and Tankfeud (328 sections, 22 files) parse with no problems, warnings or unsupported items.
- [x] `orx_references`: reverse lookup by section or asset, including heuristic single-line Nim creation sites. `orx_graph`: bounded traversal of object children, bodies/parts, graphics, animation sets/transitions, FX, cameras, sounds and assets. Distinguish certain from heuristic edges.
- [x] `orx_config_diff`: compare own literal keys and parent on disk vs RAWKEYS; report missing sections, missing keys and changed values with source lines. Test with `nim c -r -o:var/diff tests/diff.nim` and `bash tests/smoke.sh --harness` (see README for build prerequisites).
- [ ] Correlate diffs with reload events and runtime edits to distinguish causes. Add incremental invalidation by included file; currently every call reparses the tree.

Acceptance: explain why Player and Rock don't collide by tracing Body → PartList → SelfFlags/CheckMask on both sides, citing source lines and checking live state where available.

## 2. Version-matched Norx API index — high priority

- [x] `norx_api`: bidirectional local `importc` mapping with full Nim signatures, overloads and source locations; SDK discovery avoids user-specific paths and supports flat or checkout layouts.
- [ ] Link C header declarations, Doxygen text, implementation, handwritten helpers and examples. Index callbacks, enums, flags and pointer/lifetime rules with citations; mark unsupported ownership claims unknown.
- [ ] Report missing/deprecated bindings and wrapper/header drift. Cache by checkout and input fingerprints, invalidate on regeneration. Compile small examples against the selected wrapper.

Acceptance: `orxObject_SetPosition` and `setPosition` lead to the same binding without confusing sound, frame and object overloads.

## 3. Launch and reproducible gameplay scenarios

- [x] Bounded `orx_scenario` with ordered ORX commands, timed waits and watch/object/log assertions. Approval applies to the batch; failure stops subsequent steps. Tested with `tests/scenario.nim validate` and the three smoke modes.

- [x] `orx_launch` profiles for prebuilt games and disposable embedded Rockrun (`test.ini`). Route through the live session's background bash tool; use Niffler's process ID for logs and stop.
- [x] Optional `readyMs`, `orx_ready` and same-connection `launchId` checks. Bound failure evidence and optional game-side screenshots.
- [x] Live Niffler session: launched an embedded test game with `readyMs`, rejected a stale ID, discovered and invoked `level.load`, asserted input press/release, and stopped with `Command.Exit` (exit 0).
- [ ] Profile-specific seed and port selection, with game-side confirmation of the applied seed.
- [x] Connection-scoped `press`/`release`/`tap` via ORX input actions. Reject unknown actions, validate values before running, and release held actions on failure or disconnect. Tested with case-sensitive action names and competing connections.
- [x] Deterministic frame stepping via an opt-in `advanceTime()` hook (fixed `dt`, queues bounded to 600, restores real time after the scenario). ORX `Clock.Update` is never called. The example checks outcomes after 240 game updates, not the exact impact frame. Independent physics is not gated. Seeded *replay* of the whole game loop is still open.
- [x] `bash examples/rockrun/play.sh play`: enter and restart gameplay via input, load the first cave and drop a real boulder above the hero twice, stepping the fall at 1/60 s. Verify the death reason, lives, respawn and absence of `[ERROR]` log lines; deliberately fail an assertion to exercise screenshot reporting.
- [ ] Extend the pilot to navigate under an existing boulder and compare visual evidence of the death blink.

## 4. Runtime event tracing

- [x] Opt-in Nim bridge bounded ring (1024 entries) with frame, sequence, time, type, event, scalar GUIDs, names and contact positions. Capture object, physics, animation, sound, config, input and clock events; worker-thread sound packets excluded. `orx_trace` controls on/off/clear; `orx_live` trace read filters by type and reports generation resets and overwrite gaps. Smoke test covers object creation, input on/off and disabled capture; C fallback reports unsupported.
- [x] `orx_timeline`: pages the whole ring and groups events per GUID, with names from object events and physics contact details recorded on both sides, first/last frame and event counts; read-only and explicit that it only orders recorded events. `orx_trace {"action":"measure"}` compares ping latency with capture off vs on and restores the prior state (labelled a rough estimate).
- [x] Interleave changes to selected game-owned watches with engine events in `orx_timeline`. Embedded smoke measures capture off/on around repeated object creation and deletion, separately from ping latency.

## 5. Norx instrumentation

- [x] Embedded `when defined(niffler)` prototype in `tests/embedded.nim`: named JSON watches via `orx_live`, prefix filtering, explicit removal and cleanup on shutdown. No bridge import in ordinary builds.
- [x] Example gameplay watches in `examples/rockrun/niffler_watches.nim` (phase, score, diamonds, time, exit, player status/position), staged by `examples/rockrun/stage.sh` with `BRIDGE_MODE=embedded`. `bash examples/rockrun/play.sh startup play` verifies two-cave traversal, menu-to-game transition, input mode switch and level restart without editing the Rockrun checkout. No separate health field exists in Rockrun; lives and down state are exposed.
- [x] Game-owned typed action registry with read-only discovery and approved scenario invocation. Tested ordinary and instrumented builds.

## 6. Visual debugging

- [x] `orx_visual`: collect workspace screenshots with frame and full-framebuffer metadata. Compare with RGB tolerances, masks and a small diff image. Refuse arbitrary bridge paths.
- [x] `orx_visual` overlays: ORX-projected body part shapes, object bounding boxes, viewport boxes and camera markers, optional labels. Contact sheets from local frames.
- [x] Verified ORX-projected overlays in the embedded fixture: world (40,30) → screen (39.5,29.5), world (120,90) → screen (119.5,89.5), with viewport border, camera marker, body box/sphere shapes and labels rendered (7 marks). Contact sheets and overlays are covered offline in `tests/images.py`.
- [ ] Exercise a landing animation in a real game and check deterministic visual regressions; the generic fixtures cover the mechanics, not a shipping animation.

## 7. Performance profiling

- [x] `orx_profile`: frame-time percentiles (p50/p95/p99/min/max/mean), fps, recent frame times and live structure counts from the bridge tick; optional reset for warm-up. Trace overhead is measured separately in the embedded smoke test.
- [x] Subsystem timings and allocation pressure: ORX's `orxMemory_GetUsage` and profiler markers are present in the dynamic debug library and populate at runtime (verified live: `orxRender_RenderAll`, `orxDisplay_Swap`, 4 MiB main-arena usage). `markers:true` returns the top markers for the last frame plus per-type memory. The bridge resolves these symbols with `dynlib` so a build without them degrades to absent fields instead of failing to link.
- [ ] Compare a repeatable scenario against a stored baseline with tolerances; the profiles themselves are sampled on demand only.

## End-to-end milestone

Understand request → inspect code/config → consult local bindings → edit → lint → compile → launch test profile → exercise scenario → inspect state, events and screenshots → fix and repeat. Stop on missing approvals or ambiguous evidence. Return a compact report with source locations, commands, observed vs expected results and artifact paths. Track elapsed time, tool calls and context size on the same task before and after each milestone.
