#!/usr/bin/env python3
"""Inject opt-in watches into a disposable copy, never a game checkout."""
from pathlib import Path
import sys

src = Path(sys.argv[1])
module = Path(sys.argv[2])
game = src / "rockrun.nim"
text = game.read_text()
module.write_text((src.parent / "niffler_watches.nim").read_text())
assert text.count("import screenshots\n") == 1
text = text.replace("import screenshots\n", "import screenshots\nwhen defined(niffler):\n  import nifflerbridge, niffler_watches\n")
assert text.count("proc init(): orxSTATUS {.cdecl.} =\n") == 1
text = text.replace("proc init(): orxSTATUS {.cdecl.} =\n",
    "proc init(): orxSTATUS {.cdecl.} =\n  when defined(niffler):\n    if initNiffler() == STATUS_FAILURE: return STATUS_FAILURE\n    installRockrunWatches(reloadLevel, proc(): bool = net.netActive())\n")
assert text.count("  let deltaTime = clockInfo.fDT.float32\n") == 1
text = text.replace("  let deltaTime = clockInfo.fDT.float32\n",
    "  let deltaTime = when defined(niffler): advanceTime(clockInfo.fDT.float32) else: clockInfo.fDT.float32\n")
assert text.count("proc exit() {.cdecl.} =\n") == 1
text = text.replace("proc exit() {.cdecl.} =\n", "proc exit() {.cdecl.} =\n  when defined(niffler): stopNiffler()\n")
game.write_text(text)
