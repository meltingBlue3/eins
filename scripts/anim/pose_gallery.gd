extends Node2D
## Dev tool: every unit and enemy frozen in its key animation frames, side by side and
## magnified, for tuning Motion by eye. `-- --poses=<dir>` saves every page in pages():
## rig_<id>.png and rig_zoom_<id>.png per rigged character, then units.png and enemies.png.

const Motion = preload("res://scripts/anim/motion.gd")
const Puppet = preload("res://scripts/anim/puppet.gd")
const Rig = preload("res://scripts/anim/rig.gd")
const SimUnit = preload("res://scripts/sim/sim_unit.gd")
const SimEnemy = preload("res://scripts/sim/sim_enemy.gd")
const GameData = preload("res://scripts/game_data.gd")
const ArtStyle = preload("res://scripts/art_style.gd")
const Draw = preload("res://scripts/ui/draw_util.gd")

const UNIT_COLS := [
	["待机", "idle", 0.0], ["待机", "idle", 1.2], ["前摇", "windup", 0.5], ["前摇满", "windup", 0.999],
	["出手", "strike", 0.05], ["出手顶点", "strike", 0.15], ["收招", "strike", 0.4], ["收招", "strike", 0.7],
	["受击", "hurt", 0.02], ["受击", "hurt", 0.4], ["落地", "drop", 0.08], ["落地", "drop", 0.2],
]
## Walk columns are gait phases: foot down, mid-stride, the other foot down, mid-stride.
const ENEMY_COLS := [
	["行走", "walk", 0.0], ["行走", "walk", 1.57], ["行走", "walk", 3.14], ["行走", "walk", 4.71],
	["前摇满", "windup", 0.999], ["出手顶点", "strike", 0.15], ["受击", "hit", 0.02],
	["出现", "spawn", 0.3], ["消散", "dissolve", 0.1], ["消散", "dissolve", 0.4], ["消散", "dissolve", 0.75],
]
const ZOOM := 1.35

var page := "units"
var rig_id := ""  # which rig the "rig" and "rig_zoom" pages show


## Every page as [page, rig id]: a sheet and a close-up per rigged unit or enemy, then the overviews.
static func pages() -> Array:
	var out := []
	for id in GameData.UNIT_ORDER + GameData.ENEMIES.keys():
		if Rig.find(id) != null:
			out.append(["rig", id])
			out.append(["rig_zoom", id])
	out.append(["units", ""])
	out.append(["enemies", ""])
	return out


func _draw() -> void:
	draw_rect(Rect2(0, 0, 1280, 720), Color("3a4458"))
	if page == "rig":
		_draw_rig_page(rig_id)
		return
	if page == "rig_zoom":
		_draw_rig_zoom(rig_id)
		return
	var cols: Array = UNIT_COLS if page == "units" else ENEMY_COLS
	var ids: Array = GameData.UNIT_ORDER if page == "units" else GameData.ENEMIES.keys()
	var cw := 1280.0 / cols.size()
	var rh := 680.0 / ids.size()
	for c in cols.size():
		Draw.text_c(self, Vector2(cw * (c + 0.5), 18), cols[c][0], 15, Color.WHITE)
	for r in ids.size():
		var id: String = ids[r]
		var folder := "units" if page == "units" else "enemies"
		var t := ArtStyle.tex(folder, id)
		if t == null:
			continue
		var size := ArtStyle.screen_size(t)
		var zoom := minf(ZOOM, minf((cw - 8.0) / size.x, (rh - 30.0) / size.y))
		var rig = Rig.find(id)
		for c in cols.size():
			var feet := Vector2(cw * (c + 0.5), 40.0 + rh * (r + 1) - 14.0)
			if rig != null:
				_draw_rig_zoomed(rig, feet, _rig_pose(id, cols[c][1], cols[c][2]), zoom)
				continue
			var pose := _unit_pose(id, cols[c][1], cols[c][2]) if page == "units" else _enemy_pose(id, cols[c][1], cols[c][2])
			# Magnify by scaling every pixel distance in the pose (Draw.ellipse resets transforms).
			for key in ["offset", "lean", "wave"]:
				pose[key] *= zoom
			Draw.ellipse(self, feet + Vector2(pose["offset"].x, 0), Vector2(size.x * 0.4, size.x * 0.12) * zoom, Color(0, 0, 0, 0.4 * pose["alpha"]))
			Puppet.draw(self, t, feet, size * zoom, false, pose)


## One rig: the original sprite next to the rig at rest, then its moves and its exit, big.
func _draw_rig_page(id: String) -> void:
	var rig = Rig.find(id)
	if rig == null:
		return
	var enemy := GameData.ENEMIES.has(id)
	var t := ArtStyle.tex("enemies" if enemy else "units", id)
	var size := ArtStyle.screen_size(t)
	var z := minf(2.3, minf(200.0 / size.x, 250.0 / size.y))
	var rest := Puppet.rest()
	var cells := [["原立绘", null], ["骨骼 · 静止", {"g": rest, "layers": []}]]
	if enemy:
		for k in [0.0, 0.5, 1.0, 1.5]:
			cells.append(["行走 %.1f" % k, {"g": rest, "layers": [["walk", k, 1.0]]}])
		cells.append(["前摇 1.0", {"g": rest, "layers": [["windup", 1.0, 1.0]]}])
	else:
		for i in 2:
			cells.append(["待机 %d" % (i + 1), {"g": rest, "layers": [["idle", 0.6 + i * 1.2, 1.0]]}])
		for k in [0.5, 1.0]:
			cells.append(["前摇 %.1f" % k, {"g": rest, "layers": [["windup", k, 1.0]]}])
	for k in [0.0, 0.08, 0.25]:
		cells.append(["出手 %.2fs" % k, {"g": rest, "layers": [["strike", k, 1.0]]}])
	cells.append(["受击", {"g": rest, "layers": [["idle", 0.0, 1.0], ["hurt", 0.02, 1.0]]}])
	for k in ([0.4] if enemy else [0.2, 0.45]):
		cells.append([("消散 %.0f%%" if enemy else "倒下 %.0f%%") % (k * 100), _exit_pose(id, k)])
	for i in cells.size():
		var feet := Vector2(105 + (i % 6) * 214, 330 + (i / 6) * 340)
		Draw.text_c(self, Vector2(feet.x, feet.y - 270), cells[i][0], 16, Color.WHITE)
		if cells[i][1] == null:
			Puppet.draw(self, t, feet, size * z, false, Puppet.rest())
		else:
			_draw_rig_zoomed(rig, feet, cells[i][1], z)


## Close-up of one rig at rest, wound up and striking, for checking joints.
func _draw_rig_zoom(id: String) -> void:
	var rig = Rig.find(id)
	if rig == null:
		return
	var t := ArtStyle.tex("enemies" if GameData.ENEMIES.has(id) else "units", id)
	var size := ArtStyle.screen_size(t)
	var z := minf(6.5, minf(400.0 / size.x, 640.0 / size.y))
	var cells := [["静止", []], ["前摇满", [["windup", 1.0, 1.0]]], ["出手 0.08s", [["strike", 0.08, 1.0]]]]
	for i in cells.size():
		var feet := Vector2(200 + i * 420, 700)
		Draw.text_c(self, Vector2(feet.x, 20), cells[i][0], 18, Color.WHITE)
		_draw_rig_zoomed(rig, feet, {"g": Puppet.rest(), "layers": cells[i][1]}, z)


## The exit of a rigged unit (falling) or enemy (dissolving), `k` of the way through.
func _exit_pose(id: String, k: float) -> Dictionary:
	var m := Motion.new()
	m.clock = 10.0
	if GameData.ENEMIES.has(id):
		m.on_event({"type": "kill", "enemy": SimEnemy.new(1, id, GameData.ENEMIES[id], Vector2.ZERO)})
	else:
		m.on_event({"type": "unit_down", "unit": SimUnit.new(1, id, GameData.UNITS[id], Vector2i.ZERO)})
	m.ghosts[0]["t0"] = m.clock - k * float(m.ghosts[0]["d"])
	return m.ghost_rig(m.ghosts[0], 0.0)


## A rig's pose for one overview column, through the same Motion calls the battle uses.
func _rig_pose(id: String, kind: String, k: float) -> Dictionary:
	if GameData.UNITS.has(id):
		var set := _unit_setup(id, kind, k)
		return set[1].unit_rig(set[0], set[2])
	var es := _enemy_setup(id, kind, k)
	return es[1].ghost_rig(es[2], 0.3) if es[2] != null else es[1].enemy_rig(es[0], 0.3)


func _draw_rig_zoomed(rig, feet: Vector2, rp: Dictionary, zoom: float) -> void:
	var g: Dictionary = rp["g"].duplicate()
	g["sx"] *= zoom
	g["sy"] *= zoom
	g["offset"] *= zoom
	Draw.ellipse(self, feet + Vector2(g["offset"].x, 0), Vector2(22, 6) * zoom, Color(0, 0, 0, 0.4 * g["alpha"]))
	rig.draw(self, feet, false, rig.sample(rp["layers"]), g)


func _unit_pose(id: String, kind: String, k: float) -> Dictionary:
	var set := _unit_setup(id, kind, k)
	return set[1].unit_pose(set[0], set[2])


## A fake unit and a Motion primed to show `kind` at progress `k`: [unit, motion, rt].
func _unit_setup(id: String, kind: String, k: float) -> Array:
	var u = SimUnit.new(1, id, GameData.UNITS[id], Vector2i.ZERO)
	var m := Motion.new()
	m.clock = 10.0
	var s: Dictionary = m._state(u)
	s["born"] = 0.0
	var st: Dictionary = Motion.UNIT_STYLE[id]
	var rt := 0.0
	match kind:
		"idle":
			rt = k
		"windup":
			s["atk"] = m.clock - 0.5
			u.atk_timer = float(st["windup"]) * (1.0 - k)
		"strike":
			s["atk"] = m.clock - k * Motion.STRIKE
			u.atk_timer = 1.0
		"hurt":
			s["hurt"] = m.clock - k * Motion.HURT
		"drop":
			s["born"] = m.clock - k
	return [u, m, rt]


func _enemy_pose(type: String, kind: String, k: float) -> Dictionary:
	var es := _enemy_setup(type, kind, k)
	return es[1].ghost_pose(es[2], 0.3) if es[2] != null else es[1].enemy_pose(es[0], 0.3)


## A fake enemy and a Motion primed to show `kind` at progress `k`: [enemy, motion, ghost or null].
func _enemy_setup(type: String, kind: String, k: float) -> Array:
	var e = SimEnemy.new(1, type, GameData.ENEMIES[type], Vector2.ZERO)
	var m := Motion.new()
	m.clock = 10.0
	var s: Dictionary = m._state(e)
	s["born"] = 0.0
	var st: Dictionary = Motion.ENEMY_STYLE[type]
	var holder = SimUnit.new(2, "warden", GameData.UNITS["warden"], Vector2i.ZERO)
	match kind:
		"walk":
			s["walk"] = k * float(st["stride"]) / PI
		"windup":
			e.blocker = holder
			e.atk_timer = float(st["windup"]) * (1.0 - k)
		"strike":
			e.blocker = holder
			e.atk_timer = 2.0
			s["atk"] = m.clock - k * Motion.STRIKE
		"hit":
			s["hurt"] = m.clock - k * Motion.HIT
		"spawn":
			s["born"] = m.clock - k * Motion.SPAWN
		"dissolve":
			m.on_event({"type": "kill", "enemy": e})
			var g: Dictionary = m.ghosts[0]
			g["t0"] = m.clock - k * float(g["d"])
			return [e, m, g]
	return [e, m, null]
