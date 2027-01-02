## Read-only geometry snapshot for visual overlays. World coordinates come from
## ORX's own bodies/bounding boxes; screen projection uses ORX's viewport and
## camera, so nothing here guesses a camera transform or game layout.
import std/[json, math, strutils]
import norx

const
  maxObjects = 100
  maxParts = 24
  shapeTypes = [BODY_PART_DEF_KU32_FLAG_SPHERE, BODY_PART_DEF_KU32_FLAG_BOX,
                BODY_PART_DEF_KU32_FLAG_MESH, BODY_PART_DEF_KU32_FLAG_EDGE,
                BODY_PART_DEF_KU32_FLAG_CHAIN]

type
  View = object
    vp: ptr orxVIEWPORT
    name: string
    box: orxAABOX
    hasBox: bool
    camName: string
    camPos: orxVECTOR

proc vec3(x, y, z: float32): orxVECTOR = (fX: x, fY: y, fZ: z)
proc vec(v: orxVECTOR): JsonNode = %*[v.fX, v.fY, v.fZ]
proc screen(vp: ptr orxVIEWPORT; p: orxVECTOR): JsonNode =
  var projected: orxVECTOR
  var input = p
  if getScreenPosition(addr input, vp, addr projected) == nil: return newJNull()
  %*[projected.fX, projected.fY, projected.fZ]

proc rotate(v: orxVECTOR; angle: float32): orxVECTOR =
  let c = cos(angle)
  let s = sin(angle)
  result.fX = c * v.fX - s * v.fY
  result.fY = s * v.fX + c * v.fY
  result.fZ = v.fZ

proc worldPoint(bodyPos: orxVECTOR; angle: float32; local: orxVECTOR): orxVECTOR =
  let r = rotate(local, angle)
  result.fX = bodyPos.fX + r.fX
  result.fY = bodyPos.fY + r.fY
  result.fZ = bodyPos.fZ + r.fZ

proc addScreen(points: JsonNode; views: seq[View]): JsonNode =
  result = newJObject()
  for view in views:
    var rows = newJArray()
    for p in points:
      rows.add screen(view.vp, vec3(p[0].getFloat, p[1].getFloat, p[2].getFloat))
    result[view.name] = rows

proc partShape(def: ptr orxBODY_PART_DEF; bodyPos: orxVECTOR; angle: float32): JsonNode =
  let flags = def.u32Flags
  let scale = def.vScale
  if (flags and BODY_PART_DEF_KU32_FLAG_SPHERE.uint32) != 0:
    let local = vec3(def.anon0.stSphere.vCenter.fX * scale.fX, def.anon0.stSphere.vCenter.fY * scale.fY, def.anon0.stSphere.vCenter.fZ * scale.fZ)
    let c = worldPoint(bodyPos, angle, local)
    let radius = def.anon0.stSphere.fRadius * 0.5 * (abs(scale.fX) + abs(scale.fY))
    return %*{"type": "sphere", "center": vec(c), "radius": radius}
  if (flags and BODY_PART_DEF_KU32_FLAG_BOX.uint32) != 0:
    let x0 = def.anon0.stAABox.stBox.vTL.fX * scale.fX
    let y0 = def.anon0.stAABox.stBox.vTL.fY * scale.fY
    let x1 = def.anon0.stAABox.stBox.vBR.fX * scale.fX
    let y1 = def.anon0.stAABox.stBox.vBR.fY * scale.fY
    let corners = [vec3(x0, y0, 0.0'f32), vec3(x1, y0, 0.0'f32),
                   vec3(x1, y1, 0.0'f32), vec3(x0, y1, 0.0'f32)]
    var pts = newJArray()
    for c in corners: pts.add vec(worldPoint(bodyPos, angle, c))
    return %*{"type": "box", "points": pts}
  if (flags and BODY_PART_DEF_KU32_FLAG_MESH.uint32) != 0:
    let n = min(def.anon0.stMesh.u32VertexCount.int, 8)
    var pts = newJArray()
    for i in 0..<n:
      let v = def.anon0.stMesh.avVertices[i]
      pts.add vec(worldPoint(bodyPos, angle,
        vec3(v.fX * scale.fX, v.fY * scale.fY, v.fZ * scale.fZ)))
    return %*{"type": "mesh", "points": pts}
  if (flags and BODY_PART_DEF_KU32_FLAG_EDGE.uint32) != 0:
    var pts = newJArray()
    for i in 0..1:
      let v = def.anon0.stEdge.avVertices[i]
      pts.add vec(worldPoint(bodyPos, angle,
        vec3(v.fX * scale.fX, v.fY * scale.fY, v.fZ * scale.fZ)))
    return %*{"type": "edge", "points": pts}
  %*{"type": "unsupported"}

proc geometrySnapshot*(filter = ""; limit = 40): JsonNode =
  var views: seq[View]
  var vp = cast[ptr orxVIEWPORT](getFirst(STRUCTURE_ID_VIEWPORT))
  while vp != nil:
    var view = View(vp: vp, name: $getName(vp))
    view.hasBox = getBox(vp, addr view.box) != nil
    let cam = getCamera(vp)
    if cam != nil:
      view.camName = $getName(cam)
      discard getPosition(cam, addr view.camPos)
    views.add view
    vp = cast[ptr orxVIEWPORT](getNext(cast[pointer](vp)))

  var viewRows = newJArray()
  for view in views:
    var row = %*{"name": view.name, "camera": view.camName,
                 "cameraPosition": vec(view.camPos),
                 "enabled": isEnabled(view.vp).uint32 != 0, "bounds": nil}
    if view.hasBox:
      row["bounds"] = %*[view.box.vTL.fX, view.box.vTL.fY,
                         view.box.vBR.fX, view.box.vBR.fY]
    viewRows.add row

  let wanted = clamp(limit, 1, maxObjects)
  var objects = newJArray()
  var obj: ptr orxOBJECT = nil
  var seen = 0
  while true:
    obj = getNext(obj, high(orxSTRINGID))
    if obj == nil or seen >= wanted: break
    let name = $getName(obj)
    if filter.len > 0 and filter notin name: continue
    inc seen
    var row = %*{"guid": "0x" & cast[ptr orxSTRUCTURE](obj).u64GUID.toHex(16),
                 "name": name, "enabled": isEnabled(obj).uint32 != 0,
                 "bounds": nil, "shapes": newJArray()}
    var box: orxOBOX
    if getBoundingBox(obj, addr box) != nil:
      # OBox axes are already scaled; position/pivot are world-space.
      let base = vec3(box.vPosition.fX - box.vPivot.fX, box.vPosition.fY - box.vPivot.fY, box.vPosition.fZ - box.vPivot.fZ)
      var pts = newJArray()
      for (ax, ay, az) in [(0.0'f32, 0.0'f32, 0.0'f32), (1.0'f32, 0.0'f32, 0.0'f32),
                           (1.0'f32, 1.0'f32, 0.0'f32), (0.0'f32, 1.0'f32, 0.0'f32)]:
        let p = worldPoint(base, 0.0'f32,
          vec3(ax * box.vX.fX + ay * box.vY.fX, ax * box.vX.fY + ay * box.vY.fY, ax * box.vZ.fZ))
        pts.add vec(p)
      let center = vec3(
        base.fX + (box.vX.fX + box.vY.fX) * 0.5,
        base.fY + (box.vX.fY + box.vY.fY) * 0.5,
        base.fZ + box.vZ.fZ * 0.5)
      row["bounds"] = %*{"corners": pts, "center": vec(center),
                         "screen": addScreen(pts, views)}
    let body = cast[ptr orxBODY](internal_orxObject_GetStructure(obj, STRUCTURE_ID_BODY))
    if body != nil:
      var bpos: orxVECTOR
      discard getPosition(body, addr bpos)
      let angle = getRotation(body)
      var part = getNextPart(body, nil)
      var pcount = 0
      while part != nil and pcount < maxParts:
        let def = getPartDef(part)
        if def != nil:
          var shape = partShape(def, bpos, angle)
          if shape["type"].getStr == "sphere":
            let c = shape["center"]
            shape["screen"] = newJObject()
            for view in views:
              shape["screen"][view.name] = screen(view.vp,
                vec3(c[0].getFloat, c[1].getFloat, c[2].getFloat))
          elif shape.hasKey("points"):
            shape["screen"] = addScreen(shape["points"], views)
          row["shapes"].add shape
        part = getNextPart(body, part)
        inc pcount
    objects.add row
  result = %*{"ok": true, "viewports": viewRows, "objects": objects,
              "count": objects.len, "limited": seen >= wanted}
