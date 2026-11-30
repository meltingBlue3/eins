extends Node2D
## Dev tool: every unit and enemy frozen in its key animation frames, side by side and
## magnified, for tuning Motion by eye. `-- --poses=<dir>` saves units.png and enemies.png.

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
const ENEMY_COLS := [
	["行走", "walk", 0.0], ["行走", "walk", 0.8], ["行走", "walk", 1.57], ["行走", "walk", 2.4],
	["前摇满", "windup", 0.999], ["出手顶点", "strike", 0.15], ["受击", "hit", 0.02],
	["出现", "spawn", 0.3], ["消散", "dissolve", 0.1], ["消散", "dissolve", 0.4], ["消散", "dissolve", 0.75],
]
const ZOOM := 1.35

var page := "units"


func _draw() -> void:
	draw_rect(Rect2(0, 0, 1280, 720), Color("3a4458"))
	if page == "rig":
		_draw_rig_page()
		return
	if page == "rig_zoom":
		_draw_rig_zoom()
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
		for c in cols.size():
			var feet := Vector2(cw * (c + 0.5), 40.0 + rh * (r + 1) - 14.0)
			var rig = Rig.find(id) if page == "units" else null
			if rig != null:
				var set: Array = _unit_setup(id, cols[c][1], cols[c][2])
				var rp: Dictionary = set[1].unit_rig(set[0], set[2])
				_draw_rig_zoomed(rig, feet, rp, ZOOM)
				continue
			var pose := _unit_pose(id, cols[c][1], cols[c][2]) if page == "units" else _enemy_pose(id, cols[c][1], cols[c][2])
			# Magnify by scaling every pixel distance in the pose (Draw.ellipse resets transforms).
			for key in ["offset", "lean", "wave"]:
				pose[key] *= zoom
			Draw.ellipse(self, feet + Vector2(pose["offset"].x, 0), Vector2(size.x * 0.4, size.x * 0.12) * zoom, Color(0, 0, 0, 0.4 * pose["alpha"]))
			Puppet.draw(self, t, feet, size * zoom, false, pose)


## Rigged units: the original sprite next to the rig at rest, then its attack and fall, big.
func _draw_rig_page() -> void:
	for id in GameData.UNIT_ORDER:
		var rig = Rig.find(id)
		if rig == null:
			continue
		var t := ArtStyle.tex("units", id)
		var z := 2.3
		var cells := [["原立绘", null], ["骨骼 · 静止", {"g": Puppet.rest(), "layers": []}]]
		for i in 2:
			cells.append(["待机 %d" % (i + 1), {"g": Puppet.rest(), "layers": [["idle", 0.6 + i * 1.2, 1.0]]}])
		for k in [0.5, 1.0]:
			cells.append(["前摇 %.1f" % k, {"g": Puppet.rest(), "layers": [["windup", k, 1.0]]}])
		for k in [0.0, 0.08, 0.25]:
			cells.append(["出手 %.2fs" % k, {"g": Puppet.rest(), "layers": [["strike", k, 1.0]]}])
		cells.append(["受击", {"g": Puppet.rest(), "layers": [["idle", 0.0, 1.0], ["hurt", 0.02, 1.0]]}])
		var u = SimUnit.new(1, id, GameData.UNITS[id], Vector2i.ZERO)
		for k in [0.2, 0.45, 0.7]:
			var m := Motion.new()
			m.clock = 10.0
			m.on_event({"type": "unit_down", "unit": u})
			m.ghosts[0]["t0"] = m.clock - k * float(m.ghosts[0]["d"])
			cells.append(["倒下 %.0f%%" % (k * 100), m.ghost_rig(m.ghosts[0], 0.0)])
		for i in cells.size():
			var feet := Vector2(105 + (i % 6) * 214, 330 + (i / 6) * 340)
			Draw.text_c(self, Vector2(feet.x, feet.y - 270), cells[i][0], 16, Color.WHITE)
			if cells[i][1] == null:
				Puppet.draw(self, t, feet, ArtStyle.screen_size(t) * z, false, Puppet.rest())
			else:
				_draw_rig_zoomed(rig, feet, cells[i][1], z)
		return


## Close-up of each rig at rest, wound up and striking, for checking joints.
func _draw_rig_zoom() -> void:
	for id in GameData.UNIT_ORDER:
		var rig = Rig.find(id)
		if rig == null:
			continue
		var cells := [["静止", []], ["前摇满", [["windup", 1.0, 1.0]]], ["出手 0.08s", [["strike", 0.08, 1.0]]]]
		for i in cells.size():
			var feet := Vector2(200 + i * 420, 700)
			Draw.text_c(self, Vector2(feet.x, 20), cells[i][0], 18, Color.WHITE)
			_draw_rig_zoomed(rig, feet, {"g": Puppet.rest(), "layers": cells[i][1]}, 6.5)
		return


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
			return m.ghost_pose(g, 0.3)
	return m.enemy_pose(e, 0.3)
