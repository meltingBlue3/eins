extends Node2D
## Dev tool: every unit and enemy frozen in its key animation frames, side by side and
## magnified, for tuning Motion by eye. `-- --poses=<dir>` saves units.png and enemies.png.

const Motion = preload("res://scripts/anim/motion.gd")
const Puppet = preload("res://scripts/anim/puppet.gd")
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
			var pose := _unit_pose(id, cols[c][1], cols[c][2]) if page == "units" else _enemy_pose(id, cols[c][1], cols[c][2])
			# Magnify by scaling every pixel distance in the pose (Draw.ellipse resets transforms).
			for key in ["offset", "lean", "wave"]:
				pose[key] *= zoom
			Draw.ellipse(self, feet + Vector2(pose["offset"].x, 0), Vector2(size.x * 0.4, size.x * 0.12) * zoom, Color(0, 0, 0, 0.4 * pose["alpha"]))
			Puppet.draw(self, t, feet, size * zoom, false, pose)


func _unit_pose(id: String, kind: String, k: float) -> Dictionary:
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
	return m.unit_pose(u, rt)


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
