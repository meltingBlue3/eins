extends RefCounted
## Cut-out skeletal rig: separate part images hung on a bone tree, posed by keyframed clips.
## Same idea as a Spine rig. The art is drawn once in pieces, and every animation is just
## bone keys. A unit with a rig is drawn this way; units without one fall back to Puppet.
##
## Rigs live in assets/art/<style>/rigs/<id>/ (rig.json plus one PNG per part, stored at 2x).
## They are built by tools/art/rig_build.py from art_src/rigs/<id>.json; edit that, not rig.json.
##
## Clips: {name: {"len": s, "loop": bool, "keys": {bone: {"rot": [[t, deg], ...],
##   "pos": [[t, x, y], ...], "scl": [[t, sx, sy], ...]}}}}. Every key is an offset from the
##   rest pose (scale keys are multipliers), so clips add and blend freely. A key may end with
##   an ease for the segment that starts there: "lin", "in", "out" or "step" (default smooth).
##   A clip may also carry "raise": {"slots": [bone, ...], "above": bone, "from": t, "to": t}: while it
##   plays between those times, those parts are drawn just above `above` (a draw-order key, e.g. an
##   arm that lives under a cape but swings up in front of it).

const ArtStyle = preload("res://scripts/art_style.gd")
const Puppet = preload("res://scripts/anim/puppet.gd")

const RIM := Color(0.886, 0.659, 0.337)  # the warm lamplight rim every unit sprite has
const RIM_WIDTH := 1.5

static var _cache := {}  # "style/id" -> rig, or null when that unit has no rig

var bones: Array = []  # {parent: int, rest: Vector2, r: float}, parents first
var slots: Array = []  # {bone: int, tex: Texture2D, pivot: Vector2}, back to front
var clips := {}  # name -> {len, loop, tracks: {bone: {rot|pos|scl: [{t, v, e}]}}}
var anchor = null  # {bone: int, at: Vector2}
var swing = null  # {bone: int, radius, from, to}: blade arc for melee hits (degrees from up, facing right)
var height := 0.0  # rest height above the feet, screen px
var rim_color := RIM  # outline around the whole figure; enemies use their cold dark ink instead
var rim_width := RIM_WIDTH
var strings: Array = []  # bowstrings: {bone, top, bottom, nock_bone, nock, color, width}, drawn live


## The rig for unit or enemy `id` in the current art style, or null if it has none.
static func find(id: String):
	var key := ArtStyle.style_id() + "/" + id
	if not _cache.has(key):
		var dir := "res://assets/art/%s/rigs/%s/" % [ArtStyle.style_id(), id]
		_cache[key] = load("res://scripts/anim/rig.gd").new(dir) if FileAccess.file_exists(dir + "rig.json") else null
	return _cache[key]


static func clear_cache() -> void:
	_cache.clear()


func _init(dir: String) -> void:
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir + "rig.json"))
	var names := {}
	for b in data["bones"]:
		names[b["name"]] = bones.size()
		bones.append({"parent": int(b["parent"]), "rest": Vector2(b["x"], b["y"]), "r": deg_to_rad(float(b["r"]))})
	for s in data["slots"]:
		slots.append({"bone": int(s["bone"]), "tex": load(dir + s["image"]), "pivot": Vector2(s["pivot"][0], s["pivot"][1])})
	var sw = data.get("swing")
	if sw != null:
		swing = {"bone": int(sw["bone"]), "radius": float(sw["radius"]), "from": float(sw["from"]), "to": float(sw["to"])}
	var a = data.get("anchor")
	if a != null:
		anchor = {"bone": int(a["bone"]), "at": Vector2(a["x"], a["y"])}
	for st in data.get("strings", []):
		strings.append({"bone": int(st["bone"]), "top": _v(st["top"]), "bottom": _v(st["bottom"]),
			"nock_bone": int(st["nock_bone"]), "nock": _v(st["nock"]),
			"color": Color8(int(st["color"][0]), int(st["color"][1]), int(st["color"][2])), "width": float(st["width"])})
	var rim = data.get("rim")
	if rim != null:
		rim_color = Color8(int(rim["color"][0]), int(rim["color"][1]), int(rim["color"][2]))
		rim_width = float(rim["width"])
	var slot_of := {}
	for i in slots.size():
		for bone_name in names:
			if names[bone_name] == slots[i]["bone"]:
				slot_of[bone_name] = i
	for clip_name in data["clips"]:
		var c: Dictionary = data["clips"][clip_name]
		var raise = null
		if c.has("raise"):
			var r: Dictionary = c["raise"]
			raise = {"slots": r["slots"].map(func(n): return slot_of[n]), "above": slot_of[r["above"]],
				"from": float(r["from"]), "to": float(r["to"])}
		var tracks := {}
		for bone_name in c["keys"]:
			var tr := {}
			for channel in c["keys"][bone_name]:
				tr[channel] = _parse_keys(channel, c["keys"][bone_name][channel])
			tracks[names[bone_name]] = tr
		clips[clip_name] = {"len": float(c["len"]), "loop": c.get("loop", false), "tracks": tracks, "raise": raise}
	height = _rest_height()


## Adds `weight` x the clip's bone offsets at time `t` into `out`: {bone: [rot, pos, scale delta]}.
func add_clip(out: Dictionary, clip_name: String, t: float, weight := 1.0) -> void:
	var c = clips.get(clip_name)
	if c == null or weight <= 0.0:
		return
	var length: float = c["len"]
	t = fposmod(t, length) if c["loop"] else clampf(t, 0.0, length)
	var raise = c["raise"]
	if raise != null and weight >= 0.5 and t >= raise["from"] and t <= raise["to"]:
		out["raise"] = raise
	for bi in c["tracks"]:
		var tr: Dictionary = c["tracks"][bi]
		var o = out.get(bi)
		if o == null:
			o = [0.0, Vector2.ZERO, Vector2.ZERO]
			out[bi] = o
		if tr.has("rot"):
			o[0] += _eval(tr["rot"], t) * weight
		if tr.has("pos"):
			o[1] += _eval(tr["pos"], t) * weight
		if tr.has("scl"):
			o[2] += _eval(tr["scl"], t) * weight


## Bone offsets for a list of [clip, time, weight] layers.
func sample(layers: Array) -> Dictionary:
	var out := {}
	for l in layers:
		add_clip(out, l[0], l[1], l[2])
	return out


## Draws the rig standing on `feet`. `offs` comes from sample(); `g` is a whole-body pose in
## Puppet's format (offset, sx, sy, tilt, alpha, tint, flash, flash_c).
func draw(ci: CanvasItem, feet: Vector2, flip: bool, offs: Dictionary, g: Dictionary) -> void:
	var alpha: float = g.get("alpha", 1.0)
	if alpha <= 0.0:
		return
	var world := _world(feet, flip, offs, g)
	var order := _order(offs)
	var mats := []
	for s in slots:
		mats.append(world[s["bone"]] * Transform2D(0.0, Vector2(0.5, 0.5), 0.0, -s["pivot"] * 0.5))
	# The rim goes around the whole figure: every part's silhouette nudged around, under the art.
	var rim := Color(rim_color, alpha)
	var rim_s := Vector2(absf(float(g.get("sx", 1.0))), absf(float(g.get("sy", 1.0)))) * rim_width
	var steps := 16 if maxf(rim_s.x, rim_s.y) > 2.5 else 8
	for d in steps:
		var nudge := Transform2D(0.0, Vector2.from_angle(d * TAU / float(steps)) * rim_s)
		for i in slots.size():
			ci.draw_set_transform_matrix(nudge * mats[i])
			ci.draw_texture(Puppet.silhouette(slots[i]["tex"]), Vector2.ZERO, rim)
	var tint: Color = g.get("tint", Color.WHITE)
	for i in order:
		ci.draw_set_transform_matrix(mats[i])
		ci.draw_texture(slots[i]["tex"], Vector2.ZERO, Color(tint, tint.a * alpha))
		for st in strings:
			if st["bone"] == slots[i]["bone"]:
				_draw_string(ci, st, world, offs, g, Color(st["color"] * tint, alpha))
	var flash: float = g.get("flash", 0.0)
	if flash > 0.0:
		var c: Color = g.get("flash_c", Color.WHITE)
		for i in order:
			ci.draw_set_transform_matrix(mats[i])
			ci.draw_texture(Puppet.silhouette(slots[i]["tex"]), Vector2.ZERO, Color(c, c.a * flash * alpha))
	ci.draw_set_transform_matrix(Transform2D.IDENTITY)


## A bowstring from tip to tip through the nock, or straight while the arrow is loosed (its
## bone scaled to nothing). Drawn right after the bow, in screen space.
func _draw_string(ci: CanvasItem, st: Dictionary, world: Array, offs: Dictionary, g: Dictionary, c: Color) -> void:
	ci.draw_set_transform_matrix(Transform2D.IDENTITY)
	var bow: Transform2D = world[st["bone"]]
	var a: Vector2 = bow * st["top"]
	var b: Vector2 = bow * st["bottom"]
	var w: float = st["width"] * absf(float(g.get("sx", 1.0)))
	var o = offs.get(st["nock_bone"])
	if o != null and o[2].x < -0.5:
		ci.draw_line(a, b, c, w, true)
		return
	var n: Vector2 = world[st["nock_bone"]] * st["nock"]
	ci.draw_polyline(PackedVector2Array([a, n, b]), c, w, true)


static func _v(a: Array) -> Vector2:
	return Vector2(float(a[0]), float(a[1]))


## Slot draw order, back to front, after any "raise" key from the playing clips.
func _order(offs: Dictionary) -> Array:
	var order := range(slots.size())
	var raise = offs.get("raise")
	if raise == null:
		return order
	order = order.filter(func(i): return not raise["slots"].has(i))
	var at: int = order.find(raise["above"]) + 1
	for i in raise["slots"].size():
		order.insert(at + i, raise["slots"][i])
	return order


## Where shots leave from (the rig's anchor) under this pose.
func anchor_point(feet: Vector2, flip: bool, offs: Dictionary, g: Dictionary) -> Vector2:
	if anchor == null:
		return feet + Vector2(0, -height * 0.6)
	return _world(feet, flip, offs, g)[anchor["bone"]] * anchor["at"]


## Screen position of a bone's joint under this pose.
func bone_point(feet: Vector2, flip: bool, offs: Dictionary, g: Dictionary, bone: int) -> Vector2:
	return _world(feet, flip, offs, g)[bone].origin


func _world(feet: Vector2, flip: bool, offs: Dictionary, g: Dictionary) -> Array:
	var f := -1.0 if flip else 1.0
	var root := Transform2D(float(g.get("tilt", 0.0)) * f, Vector2(f * float(g.get("sx", 1.0)), float(g.get("sy", 1.0))),
		0.0, feet + Vector2(g.get("offset", Vector2.ZERO)))
	var world := []
	world.resize(bones.size())
	for i in bones.size():
		var b: Dictionary = bones[i]
		var rot: float = b["r"]
		var pos: Vector2 = b["rest"]
		var scl := Vector2.ONE
		var o = offs.get(i)
		if o != null:
			rot += o[0]
			pos += o[1]
			scl += o[2]
		var parent: Transform2D = root if b["parent"] < 0 else world[b["parent"]]
		world[i] = parent * Transform2D(rot, scl, 0.0, pos)
	return world


func _rest_height() -> float:
	var world := _world(Vector2.ZERO, false, {}, {})
	var top := 0.0
	for s in slots:
		var m: Transform2D = world[s["bone"]] * Transform2D(0.0, Vector2(0.5, 0.5), 0.0, -s["pivot"] * 0.5)
		var size: Vector2 = s["tex"].get_size()
		for corner in [Vector2.ZERO, Vector2(size.x, 0), Vector2(0, size.y), size]:
			top = minf(top, (m * corner).y)
	return -top


static func _parse_keys(channel: String, raw: Array) -> Array:
	var keys := []
	for k in raw:
		var ease := "smooth"
		if k[k.size() - 1] is String:
			ease = k[k.size() - 1]
		var v
		match channel:
			"rot":
				v = deg_to_rad(float(k[1]))
			"pos":
				v = Vector2(k[1], k[2])
			"scl":
				v = Vector2(k[1], k[2]) - Vector2.ONE
		keys.append({"t": float(k[0]), "v": v, "e": ease})
	return keys


static func _eval(keys: Array, t: float):
	if t <= keys[0]["t"]:
		return keys[0]["v"]
	for i in range(1, keys.size()):
		var b: Dictionary = keys[i]
		if t <= b["t"]:
			var a: Dictionary = keys[i - 1]
			var k := (t - float(a["t"])) / maxf(float(b["t"]) - float(a["t"]), 0.0001)
			match a["e"]:
				"lin":
					pass
				"step":
					k = 0.0
				"in":
					k = k * k
				"out":
					k = 1.0 - (1.0 - k) * (1.0 - k)
				_:
					k = k * k * (3.0 - 2.0 * k)
			return lerp(a["v"], b["v"], k)
	return keys[keys.size() - 1]["v"]
