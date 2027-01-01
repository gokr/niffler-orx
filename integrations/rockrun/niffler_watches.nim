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
        watch("player." & $(index + 1) & ".deathReason", block:
          if index < world.players.len: world.players[index].deathReason else: "")
        watch("player." & $(index + 1) & ".dying", block:
          index < world.players.len and world.players[index].respawnTimer > 0)
        watch("player." & $(index + 1) & ".vulnerable", block:
          world.hasPlayerSlot(index) and world.players[index].invulnTimer <= 0)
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

  proc installRockrunWatches*(reload: proc(); online: proc(): bool) =
    registerAction("level.load", %*{"index":"integer"}, proc(args: JsonNode): JsonNode =
      let index = args["index"].getInt
      if index notin 0..<gs.levelCount or gs.phase != phPlaying or online():
        return %*{"ok":false,"error":"Expected a valid cave index in offline play"}
      gs.levelIndex = index
      reload()
      %*{"ok":gs.phase == phIntro})
    registerAction("boulder.drop", %*{}, proc(args: JsonNode): JsonNode =
      # Fixed fixture: an empty cell directly above the starting player.
      if online() or gs.phase != phPlaying or gs.levelIndex != 0 or
          not world.hasPlayerSlot(0) or world.players[0].invulnTimer > 0:
        return %*{"ok":false,"error":"Expected a vulnerable hero in first cave offline"}
      let cell = cellOf(world.players[0].obj.getWorldPosition())
      if cell.y < 2 or cellBlocked(cell.x, cell.y-1):
        return %*{"ok":false,"error":"No space above hero"}
      let rock = spawnBoulderAt(cell.x, cell.y-1, "BoulderHuge")
      if rock == nil: return %*{"ok":false,"error":"Cannot create boulder"}
      %*{"ok": rock.setSpeed(newVector(0.0, 60.0, 0.0)) == STATUS_SUCCESS})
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
