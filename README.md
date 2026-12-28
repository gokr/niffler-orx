# niffler-orx

ORX 1.17 / Norx (Nim) game-development companion plugin for Niffler.

Built for games like Rockrun and Tankfeud: ORX config is data-driven and
fails **silently** when a section is missing or a key is mistyped, and the
norx wrapper is generated from the C headers — so the answer to "does X
behave like this?" is in the local engine tree, not in a guess.

## Components

- `orx` — tools:
  - **`orx_docs`** — version-matched engine lookup. Ripgreps the local
    norx wrapper (`$NORX_DIR/src`), ORX headers/source/plugins,
    demo/tutorial code and the local doxygen HTML, and searches the ORX
    DokuWiki (cached under `~/.cache/orx-docs`; fetch a page fully with
    `page=en/orx/config/main`).
  - **`orx_ini_validate`** — lints an ORX config tree: every
    `Body`/`PartList`/`Graphic`/`AnimationSet`(including per-animation
    mapping and transitions)/`FX`/`Font`/`Camera` reference resolves,
    sound/music/texture files exist, and Rockrun-style `[LevelN]` tables
    have valid rows, one exit, 1..4 spawns and enough diamonds.
  - `selftest` — checks the engine tree layout; `deep: true` also runs
    both tools against the resolved engine and current workspace.

Engine root resolution: `norxDir` argument → `NORX_DIR` env →
`~/tankfeud/norx`.

## Skills

- `skills/orx-dev` — ORX config semantics + norx wrapper knowledge
  (physics bodies/parts/flags, FX tracks, animation sets, input bindings,
  clocks, viewports; wrapper pitfalls; lookup order).
- `skills/rockrun-dev` — the Rockrun build/test loop (`test.ini` is
  mandatory for automated runs), ORX config gotchas, level generation,
  and the current gameplay facts (start screen/character picker, credits,
  music per cave, pre-step impact-speed snapshot for landing sounds).

The two skills mirror `~/.agents/skills/orx-dev` and
`.pi/skills/rockrun-dev` in the Rockrun repo; the plugin copy is the
version-distributed one and is kept in sync.

## Install

```bash
niffler plugin install gokr/niffler-orx        # or: /plugin install gokr/niffler-orx
```

A single-skill repo would install directly with `skill_install`; this
package ships two skills plus the `orx` component, so install it as a
plugin.
