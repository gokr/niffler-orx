# niffler-orx overview

## 1. How the component works

`niffler-orx` is one Niffler component named `orx`, plus an optional game-side bridge.

```text
                    Niffler core / agent
                             │
                    Niffler JSON envelopes
                             │
                    ┌────────▼────────┐
                    │  orx component  │
                    │  (Nim)          │
                    └───────┬─────────┘
                            │
              ┌─────────────┼──────────────┐
              │             │              │
       project files   loopback TCP     approval/session
       and SDKs        (debug game)     integration
              │             │
      discovery, lint,   live game
      lookup, graph      bridge
```

The component has three layers:

### Static layer — works without a running game

- **`orx_project`** discovers the project root, entry INI, assets, profile names, and SDK locations from `cwd` or an explicit INI. It never executes project code.
- **`orx_docs`** searches local Norx/ORX headers, source, documentation, and optionally the ORX wiki.
- **`norx_api`** maps generated Norx procedures to their imported C symbols and returns signatures, callbacks, enums, implementation locations, documentation, and examples.
- **`orx_explain`**, **`orx_graph`**, **`orx_references`**, and **`orx_ini_validate`** operate on ORX configuration.

Project discovery is configured through optional `.niffler/orx.json` files. The component has no game-specific code or defaults: any ORX project, Nim or C, uses the same path. `examples/rockrun/` is a worked example (descriptor, watches, actions, staging scripts) kept beside the component and never referenced by it.

### Live layer — a debug game

Niffler connects directly to a running game over loopback TCP. The bridge can be:

- Loaded as an ORX plugin from a small Nim shared library.
- Embedded in a Norx game with `when defined(niffler)` and `initNiffler()`.
- The older C bridge as a compatibility fallback.

The bridge runs on the game's main thread and polls nonblocking sockets from an ORX core-clock callback. It can expose:

- Engine status, objects, active commands, configuration, logs.
- Explicitly registered Nim watches.
- Bounded engine event tracing.
- Input actions and debug commands.

The live tools are:

- **`orx_ready`** — check identity and advancing frames.
- **`orx_live`** — read-only inspection, including registered action signatures.
- **`orx_config_diff`** — compare disk and live config.
- **`orx_eval`** — ordered command execution and screenshots.
- **`orx_trace`** — enable, disable, or clear event capture.
- **`orx_scenario`** — bounded inputs, typed game actions, assertions and failure evidence.
- **`orx_launch`** — start a game through Niffler's approved background-bash/process path.

### Niffler-specific integration

The component's tool schemas contain `x-harness` metadata. Niffler uses that to:

- Keep less-used tools on demand instead of injecting every schema into every prompt.
- Enforce workspace path confinement.
- Mark tools as read or write operations.
- Apply approval gates to mutations.
- Give `orx_launch` access to the current session so it can dispatch through Niffler's normal bash approval and sandboxing.
- Route startup logs and process termination through Niffler's existing `process_poll` and `process_kill` tools.

`orx_scenario` uses one connection per scenario. On a Nim bridge, held inputs are tracked per connection and reset when the scenario finishes, fails, or disconnects. State changes are not rolled back.

---

## 2. How this differs from a plain MCP setup

A normal MCP integration is usually:

```text
Agent → MCP client → MCP server (separate process) → tools
```

`niffler-orx` is:

```text
Niffler agent → Niffler component → static tools or game bridge
```

| Topic | Plain MCP server | `niffler-orx` |
|---|---|---|
| Protocol | JSON-RPC over stdio/HTTP | Native Niffler envelope messages over NATS |
| Lifecycle | Separate server process | Niffler component, managed by the harness |
| Approval | Typically client-dependent | Native Niffler approval and policy integration |
| Workspace rules | Often implemented by the server | Declared in the schema and enforced by Niffler |
| Sessions | Usually no session context | Can receive the live Niffler session lease |
| Tool discovery | MCP tool list | Niffler catalog with on-demand schemas |
| Game integration | Needs another server plus adapter | Built-in loopback bridge for running ORX games |
| Interoperability | Any MCP client | Niffler only |

The bridge itself speaks a small line-oriented TCP protocol, not MCP. That is deliberate: the game-side code must run on ORX's main thread and be embeddable in a C/C++ or Norx game without carrying a language runtime or MCP implementation into the game.

The trade-off is that this component is not a drop-in MCP server for other clients. It is a native Niffler component.

---

## 3. What Niffler can do with it

### Understand a project statically

It can:

- Find the entry INI and asset roots.
- Explain inherited configuration and cite file/line origins.
- Trace object → body → part → graphics/animation/asset dependencies.
- Find references before renaming or deleting sections.
- Validate section references and asset files.
- Map a Norx call to its ORX C declaration and documentation.

Example: ask why two objects do not collide. Niffler can traverse both bodies and parts and compare `SelfFlags` and `CheckMask`, with source locations.

### Inspect a running game

It can:

- Check the engine version, working directory, frame, and time.
- List live objects, positions, GUIDs, and hierarchy.
- Read the literals in a config section without evaluating embedded ORX commands.
- Inspect active commands and their prototypes.
- Read recent logs.
- Read explicitly registered gameplay values such as score, phase, lives, or gem count.

`orx_config_diff` compares the on-disk section against the running game's literal keys and parent.

### Treat the game as a test target

It can:

- Launch a prebuilt game or a named project profile.
- Check startup output through `process_poll`.
- Press, release, or tap ORX input actions.
- Run bounded scenarios with timed waits.
- Assert watch values, object counts, and log text.
- Fail with actual and expected values.
- Stop the process through the existing Niffler process tools.

A scenario is deliberately bounded: 32 steps and 30 seconds of total waiting. It stops at the first failure and has no rollback. On an instrumented game, `step` advances simulation by exact fixed deltas instead of real time; the port selects the endpoint and the bridge echoes the requested seed. Independent physics is not stepped by this hook.

### Observe transient events

`orx_trace` captures a bounded ring of object, physics, animation, sound, config, input, and clock events. `orx_live` can read them with type and cursor filtering.

It returns scalar data such as frames, event types, GUIDs, names, and contact positions. It does not return raw ORX pointers and does not retain object references after they are destroyed. `orx_timeline` folds the ring into a compact per-object timeline, and `orx_trace {"action":"measure"}` compares bridge latency with capture off versus on.

Add `watches` to `orx_trace` when enabling capture to see sampled value changes alongside engine events. The chronological stream preserves ordering, not causality.

### Check visual changes

`orx_visual` captures a fresh workspace screenshot with frame metadata, compares two PNG/TGA files offline, tiles frames into a contact sheet, or redraws a screenshot with ORX-projected physics shapes, bounding boxes and viewport outlines. Comparisons return a diff preview and a `passed` verdict based on per-channel tolerance and an allowed pixel count; masks exclude changing regions. All actions require approval and Python with Pillow.

### Measure frame pacing

`orx_profile` reports frame-time percentiles, fps and live structure counts sampled between bridge ticks, plus the last 20 frame times. With `markers:true` it adds ORX's own profiler timings for the last frame (render, display swap, physics, input) and per-type memory usage.

### Combine with the rest of Niffler

The ORX tools are not a closed world. A conversation can use them together with:

- `bash` for builds and tooling.
- `edit` and `git` for code changes.
- `process_*` for managed launches and logs.
- Repository search and other Niffler components.

That allows a loop like:

```text
discover project → inspect references → change code/config
→ validate → launch → exercise scenario → inspect observations
→ fix and repeat
```

---

## Important boundaries

- Static tools work without a game; live tools require a debug bridge.
- The C fallback does not support watches, trace, or managed input scenario steps.
- A process ID is not a readiness proof. Use `orx_launch` with `readyMs` or `orx_ready` with the returned `launchId`, then pass that ID to scenarios. Check gameplay readiness separately with watches.
- Approvals protect calls made through Niffler. A locally exposed debug bridge is still a development surface and should use loopback and a token.
- Tracing is opt-in and bounded; it is intended for diagnostics, not a full profiler.
