## Opt-in Rockrun watches. Copy into Rockrun's src/ to integrate upstream.
## Evaluated on the game thread; no raw ORX pointers are retained.
when defined(niffler):
  import std/[json, strutils]
  import norx
  import nifflerbridge
  import game, world

  proc installPlayersWatches() =
    ## A separate call per slot gives each closure its own captured index.
    for slot in 0..<4:
      proc installSlot(index: int) =
        watch("player." & $(index + 1) & ".active", index < world.players.len)
        watch("player." & $(index + 1) & ".lives", block:
          if index < world.players.len: world.players[index].lives else: 0)
        watch("player." & $(index + 1) & ".down", block:
          if index < world.players.len: world.players[index].down else: true)
        watch("player." & $(index + 1) & ".anim", block:
          if index < world.players.len: world.players[index].currentAnim else: "")
        watch("player." & $(index + 1) & ".position", block:
          var row = newJArray()
          if index < world.players.len and world.players[index].obj != nil and
              not world.isDestroyed(world.players[index].obj):
            var pos: orxVECTOR
            discard getWorldPosition(world.players[index].obj, addr pos)
            row = %*[pos.fX, pos.fY, pos.fZ]
          row)
      installSlot(slot)

  proc installRockrunWatches*() =
    watch("game.phase", ($gs.phase).replace("ph", "").toLowerAscii)
    watch("game.score", gs.score)
    watch("game.level", gs.levelIndex)
    watch("game.levelName", gs.levelName)
    watch("game.diamonds.collected", gs.collected)
    watch("game.diamonds.needed", gs.needed)
    watch("game.diamonds.exitOpen", gs.exitOpen)
    watch("game.timeLeft", gs.timeLeft)
    watch("game.players", gs.playerCount)
    watch("game.joined", block:
      var count = 0
      for joined in gs.joined:
        if joined: inc count
      count)
    installPlayersWatches()
    watch("run.lives", %*gs.runLives)
    watch("run.down", %*gs.runDown)
