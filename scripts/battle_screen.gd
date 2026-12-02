extends Node2D
## Battle screen: draws the board, routes input into BattleSim and turns sim events into
## effects. All game rules live in BattleSim; all HUD widgets live in BattleHud.

signal retry_requested
signal title_requested

const GameData = preload("res://scripts/game_data.gd")
const BattleSim = preload("res://scripts/sim/battle_sim.gd")
const AutoPlayer = preload("res://scripts/sim/auto_player.gd")
const BattleHud = preload("res://scripts/ui/battle_hud.gd")
const Draw = preload("res://scripts/ui/draw_util.gd")
const ArtStyle = preload("res://scripts/art_style.gd")
const Settings = preload("res://scripts/settings.gd")
const Puppet = preload("res://scripts/anim/puppet.gd")
const Motion = preload("res://scripts/anim/motion.gd")
const Rig = preload("res://scripts/anim/rig.gd")

const TILE := 80.0
const HIGH_LIP := 14.0  # visible front wall of a high-ground tile
const TILE_TINT := Color(0.72, 0.75, 0.84)
const UNIT_FEET := 26.0  # sprite feet sit this far below the cell centre
const SIM_DT := 1.0 / 60.0
const SCREEN := Vector2(1280, 720)
const BOARD_TOP := 66.0

var sim
var origin := Vector2.ZERO
var speed := 1
var paused := false
var placing := ""
var drag_from_card := false
var selected = null
var hover_cell := Vector2i(-1, -1)
var hover_override := false
var autoplayer = null
var hud

var _acc := 0.0
var _time := 0.0
var _fx: Array = []
var _flash := 0.0
var _shake := 0.0
var _shake_off := Vector2.ZERO
var _shake_later := -1.0  # seconds until a delayed shake (a brute's killing shot landing)
var _end_shown := false
var _style_seen := -1
var _flip := {}  # instance id -> facing left; kept so sprites don't flip on vertical moves
var motion := Motion.new()
var _hit_delay := {}  # enemy uid -> seconds until the shot fired at it this frame lands


func _ready() -> void:
	sim = BattleSim.new(GameData.STAGES[0])
	var board := Vector2(sim.cols, sim.rows) * TILE
	origin = Vector2((SCREEN.x - board.x) / 2.0, BOARD_TOP)
	hud = BattleHud.new()
	add_child(hud)
	hud.setup(self)
	hud.card_pressed.connect(_on_card_pressed)
	hud.speed_pressed.connect(_toggle_speed)
	hud.pause_pressed.connect(_toggle_pause)
	hud.retreat_pressed.connect(_on_retreat)
	hud.retry_pressed.connect(func(): retry_requested.emit())
	hud.title_pressed.connect(func(): title_requested.emit())


func _exit_tree() -> void:
	motion.ghosts.clear()
	sim.dispose()
	Puppet.clear_cache()
	Rig.clear_cache()


func enable_autoplay(plan: Array) -> void:
	autoplayer = AutoPlayer.new(plan)


## Where a unit stands on screen (for HUD widgets that follow it).
func unit_screen_pos(u) -> Vector2:
	return _tp(u.pos)


func open_pause_menu() -> void:
	paused = true
	hud.open_pause_menu()


func open_settings() -> void:
	hud.open_settings()


func close_menus() -> void:
	paused = false
	hud.close_menus()


# --- Loop ------------------------------------------------------------------

func _process(delta: float) -> void:
	_time += delta
	var steps := 0
	if not paused and sim.status == "playing":
		_acc = minf(_acc + delta * speed, 0.25)
		while _acc >= SIM_DT:
			_acc -= SIM_DT
			if autoplayer != null:
				autoplayer.update(sim)
			sim.step(SIM_DT)
			steps += 1
	elif sim.status != "playing" and not paused:
		steps = roundi(delta / SIM_DT)  # let exits and idles finish on the result screen
	motion.update(sim, steps * SIM_DT)
	for e in motion.footfalls:
		if e.type == "brute":
			_fx_dust(_enemy_feet(e), 0.0, 0.7)
	if ArtStyle.current != _style_seen:
		_style_seen = ArtStyle.current
		hud.apply_style()
	_consume_events()
	_update_fx(delta)
	if not hover_override:
		hover_cell = _px_to_cell(get_global_mouse_position())
	if selected != null and not selected.alive:
		selected = null
	hud.refresh()
	if sim.status != "playing" and not _end_shown:
		_end_shown = true
		placing = ""
		selected = null
		paused = false
		hud.show_result(sim.status == "won", sim.stars())
	queue_redraw()


# --- Input -----------------------------------------------------------------

func _input(event: InputEvent) -> void:
	# A drag that started on a card ends here, wherever the mouse is released.
	if event is InputEventMouseButton and not event.pressed and event.button_index == MOUSE_BUTTON_LEFT and drag_from_card:
		drag_from_card = false
		if placing != "" and sim.deploy_block_reason(placing, hover_cell) == "":
			_try_deploy(hover_cell)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_V:
		ArtStyle.cycle()
		Settings.save()
		return
	if sim.status != "playing":
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE:
				_toggle_pause()
				return
			KEY_ESCAPE:
				if hud.is_menu_open():
					close_menus()
				else:
					_cancel()
				return
	if paused:
		return  # the pause menu owns input until it closes
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_on_board_click(_px_to_cell(get_global_mouse_position()))
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			_cancel()
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_F:
				_toggle_speed()
			KEY_1, KEY_2, KEY_3, KEY_4, KEY_5:
				var idx: int = event.keycode - KEY_1
				if idx < GameData.UNIT_ORDER.size():
					_on_card_pressed(GameData.UNIT_ORDER[idx])
					drag_from_card = false


func _on_board_click(cell: Vector2i) -> void:
	if placing != "":
		_try_deploy(cell)
		return
	var u = sim.unit_at(cell)
	selected = u if u != selected else null


func _on_card_pressed(unit_id: String) -> void:
	if sim.status != "playing" or paused:
		return
	var reason: String = sim.card_block_reason(unit_id)
	if reason != "":
		_toast(reason, get_global_mouse_position())
		return
	placing = "" if placing == unit_id else unit_id
	drag_from_card = placing != ""
	selected = null


func _try_deploy(cell: Vector2i) -> void:
	var reason: String = sim.deploy_block_reason(placing, cell)
	if reason != "":
		if sim.in_bounds(cell):
			_toast(reason, get_global_mouse_position())
		placing = ""
		return
	sim.deploy(placing, cell)
	placing = ""


func _cancel() -> void:
	placing = ""
	drag_from_card = false
	selected = null


func _toggle_pause() -> void:
	if paused:
		close_menus()
	else:
		_cancel()
		open_pause_menu()


func _toggle_speed() -> void:
	speed = 2 if speed == 1 else 1


func _on_retreat() -> void:
	if selected != null:
		sim.retreat(selected)
		selected = null


# --- Coordinates -----------------------------------------------------------

func _tp(p: Vector2) -> Vector2:
	return origin + (p + Vector2(0.5, 0.5)) * TILE + _shake_off


func _cell_rect(cell: Vector2i) -> Rect2:
	return Rect2(origin + Vector2(cell) * TILE + _shake_off, Vector2(TILE, TILE))


func _px_to_cell(px: Vector2) -> Vector2i:
	var local := (px - origin) / TILE
	return Vector2i(floori(local.x), floori(local.y))


# --- Events -> effects -----------------------------------------------------

func _consume_events() -> void:
	for ev in sim.events:
		hud.on_event(ev)
		var delay := 0.0
		match ev["type"]:
			"attack":
				delay = _fx_attack(ev)
				_hit_delay[ev["target"].uid] = delay
			"hit", "kill":
				delay = _hit_delay.get(ev["enemy"].uid, 0.0)
		motion.on_event(ev, delay)
		match ev["type"]:
			"deploy":
				var u = ev["unit"]
				var feet := _tp(u.pos) + Vector2(0, UNIT_FEET)
				_fx_ring(feet, Color(u.def["color"]), 10.0, 60.0, 0.4, -Motion.DROP)
				_fx_dust(feet, -Motion.DROP, 1.0)
			"spawn":
				_fx_ring(_tp(ev["enemy"].pos), Color("d9455f"), 10.0, 40.0, 0.35)
			"hit":
				var e = ev["enemy"]
				_fx.append({"k": "impact", "p": _enemy_center(e), "t": -delay, "d": 0.14, "ang": randf() * TAU})
				if Settings.show_damage:
					_fx_text(_enemy_center(e) + Vector2(randf_range(-18, 18), randf_range(-22, -8)), str(ev["amount"]), Color(1, 1, 1, 0.9), 15, -delay)
			"heal":
				var a: Vector2 = _unit_anchor(ev["unit"])
				var b = _tp(ev["target"].pos)
				_fx.append({"k": "line", "a": a, "b": b + Vector2(0, -20), "t": 0.0, "d": 0.3, "c": Color("8af2a0"), "w": 4.0})
				for i in 6:
					_fx.append({"k": "spark", "p": b + Vector2(randf_range(-18, 18), randf_range(-10, 16)),
						"v": Vector2(randf_range(-12, 12), randf_range(-70, -40)), "t": 0.0, "d": 0.6, "c": Color("b6ffb8")})
				_fx_text(b + Vector2(0, -26), "+%d" % ev["amount"], Color("8af2a0"), 18)
			"hurt":
				_fx_text(_tp(ev["unit"].pos) + Vector2(randf_range(-10, 10), -30), str(ev["amount"]), Color("ff8a7a"), 16)
				if ev.get("by") != null:
					_fx.append({"k": "impact", "p": _tp(ev["unit"].pos) + Vector2(0, -6), "t": 0.0, "d": 0.14, "ang": randf() * TAU})
			"kill":
				var e = ev["enemy"]
				_hit_delay.erase(e.uid)
				_fx_mist(_enemy_center(e), Color(e.def["color"]).lightened(0.45), -delay, 1.6 if e.type == "brute" else 1.0)
				if e.type == "brute":
					_shake_later = delay
			"unit_down":
				var u = ev["unit"]
				_fx_text(_tp(u.pos) + Vector2(0, -40), "%s 倒下" % u.def["name"], Color("ff8a7a"), 20)
				_fx_mist(_tp(u.pos), Color(0.9, 0.9, 1.0), -0.2, 1.2)
				_shake = 0.2
			"retreat":
				var u = ev["unit"]
				_fx_text(_tp(u.pos) + Vector2(0, -40), "撤退 +%d 费用" % ev["refund"], Color("ffd36b"), 18)
				for i in 8:
					_fx.append({"k": "spark", "p": _tp(u.pos) + Vector2(randf_range(-20, 20), randf_range(-30, 20)),
						"v": Vector2(randf_range(-10, 10), randf_range(-110, -60)), "t": -randf() * 0.15, "d": 0.6, "c": Color("ffd98a")})
			"leak":
				_flash = 0.35
				_shake = 0.3
				_fx_text(_tp(Vector2(sim.base_cell)) + Vector2(0, -44), "-%d 灯火" % ev["enemy"].def["life_cost"], Color("ff6b6b"), 24)
	sim.events.clear()


## Spawns the attack effect and returns how long until it reaches the target.
func _fx_attack(ev: Dictionary) -> float:
	var u = ev["unit"]
	var e = ev["target"]
	var a := _unit_anchor(u)  # shots leave from the bow, staff or blade, not the feet
	var b := _enemy_center(e)
	match ev["kind"]:
		"melee":
			var rig = Rig.find(u.id)
			if rig != null and rig.swing != null:
				var rp := motion.unit_rig(u, _time)
				var flip := _facing_left(u, u.face)
				var center: Vector2 = rig.bone_point(_unit_feet(u), flip, rig.sample(rp["layers"]), rp["g"], rig.swing["bone"])
				_fx.append({"k": "swing", "p": center + u.face * 6.0, "r": rig.swing["radius"], "a0": rig.swing["from"], "a1": rig.swing["to"],
					"f": -1.0 if flip else 1.0, "t": 0.0, "d": 0.16, "c": Color(u.def["color"]).lightened(0.5)})
			var ang := (b - _tp(u.pos)).angle()
			_fx.append({"k": "slash", "p": b, "ang": ang, "t": -0.03, "d": 0.2, "c": Color(u.def["color"]).lightened(0.35)})
			return 0.04
		"ranged":
			if ev["damage"] == "arts":
				_fx.append({"k": "orb", "a": a, "b": b, "t": 0.0, "d": 0.24, "c": Color("c9a0ff")})
				return 0.24
			_fx.append({"k": "arrow", "a": a, "b": b, "t": 0.0, "d": 0.16, "c": Color("f4ead2")})
			return 0.16
	return 0.0


## Effects may start with a negative `t`: they wait that long before showing.
func _fx_ring(p: Vector2, c: Color, r0: float, r1: float, d: float, t := 0.0) -> void:
	_fx.append({"k": "ring", "p": p, "r0": r0, "r1": r1, "t": t, "d": d, "c": c})


func _fx_text(p: Vector2, text: String, c: Color, size: int, t := 0.0) -> void:
	_fx.append({"k": "text", "p": p, "s": text, "t": t, "d": 0.75, "c": c, "z": size})


## Puffs of dust kicked out sideways along the ground.
func _fx_dust(feet: Vector2, t: float, scale: float) -> void:
	for i in 6:
		var side := -1.0 if i % 2 == 0 else 1.0
		_fx.append({"k": "puff", "p": feet + Vector2(side * randf_range(4, 14), randf_range(-3, 3)) * scale,
			"v": Vector2(side * randf_range(40, 90), randf_range(-24, -8)) * scale, "r": randf_range(5, 9) * scale,
			"t": t, "d": randf_range(0.35, 0.5), "c": Color(0.86, 0.83, 0.76, 0.5)})


## A fog beast boiling away: soft blobs drifting up and spreading.
func _fx_mist(p: Vector2, c: Color, t: float, scale: float) -> void:
	for i in 10:
		var ang := randf() * TAU
		_fx.append({"k": "puff", "p": p + Vector2(cos(ang), sin(ang) * 0.6) * randf_range(4, 18) * scale,
			"v": Vector2(cos(ang) * randf_range(20, 50), randf_range(-70, -30)) * scale, "r": randf_range(7, 13) * scale,
			"t": t, "d": randf_range(0.5, 0.8), "c": Color(c, 0.45)})


func _toast(text: String, p: Vector2) -> void:
	_fx_text(p + Vector2(0, -20), text, Color("ffb35c"), 20)


func _update_fx(delta: float) -> void:
	for f in _fx:
		f["t"] += delta
	_fx = _fx.filter(func(f): return f["t"] < f["d"])
	_flash = maxf(_flash - delta, 0.0)
	if _shake_later >= 0.0:
		_shake_later -= delta
		if _shake_later < 0.0:
			_shake = maxf(_shake, 0.14)
	_shake = maxf(_shake - delta, 0.0)
	_shake_off = Vector2(randf_range(-1, 1), randf_range(-1, 1)) * 7.0 * (_shake / 0.3) if _shake > 0.0 else Vector2.ZERO


# --- Drawing ---------------------------------------------------------------

func _draw() -> void:
	_draw_board()
	_draw_path_flow()
	_draw_placement()
	_draw_actors()
	_draw_fx()
	_draw_selection()
	if _flash > 0.0:
		draw_rect(Rect2(Vector2.ZERO, SCREEN), Color(0.9, 0.1, 0.15, _flash * 0.5))


func _draw_board() -> void:
	var size := Vector2(sim.cols, sim.rows) * TILE
	draw_rect(Rect2(origin - Vector2(8, 8) + _shake_off, size + Vector2(16, 16)), Color("0a0e15"))
	var ground := ArtStyle.tex("tiles", "ground")
	if ground != null:
		_draw_board_art(ground)
		_draw_fog()
	else:
		_draw_board_greybox()
	draw_rect(Rect2(origin + _shake_off, size).grow(4.0), Draw.BRASS_DARK, false, 2.0)
	_draw_gate(_tp(Vector2(sim.spawn_cell)))
	_draw_lighthouse(_tp(Vector2(sim.base_cell)))


func _draw_board_greybox() -> void:
	for r in sim.rows:
		for c in sim.cols:
			var cell := Vector2i(c, r)
			var rect := _cell_rect(cell)
			match sim.tile_at(cell):
				".", "R", "B":
					draw_rect(rect, Color("263140"))
					draw_rect(rect.grow(-2), Color("2e3a4b"))
				"^":
					draw_rect(rect, Color("1a222d"))
					var top := Rect2(rect.position + Vector2(2, 0), Vector2(TILE - 4, TILE - 12))
					draw_rect(top, Color("56677c"))
					draw_rect(Rect2(top.position, Vector2(top.size.x, 3)), Color("71849b"))


func _draw_board_art(ground: Texture2D) -> void:
	var high := ArtStyle.tex("tiles", "high")
	var wall := ArtStyle.tex("tiles", "wall")
	var sea := ArtStyle.tex("tiles", "void")
	for r in sim.rows:
		for c in sim.cols:
			var cell := Vector2i(c, r)
			var rect := _cell_rect(cell)
			match sim.tile_at(cell):
				"#":
					_draw_tile(sea, rect, cell, 1.0)
					draw_rect(rect, Color(0.02, 0.04, 0.08, 0.25))
				"^":
					var top := Rect2(rect.position, Vector2(TILE, TILE - HIGH_LIP))
					_draw_tile(high, top, cell, top.size.y / TILE)
					var lip := Rect2(top.position + Vector2(0, top.size.y), Vector2(TILE, HIGH_LIP))
					var q := wall.get_size() / 2.0
					draw_texture_rect_region(wall, lip, Rect2(Vector2((cell.x % 2) * q.x, q.y * 0.4), Vector2(q.x, q.y * HIGH_LIP / TILE)), TILE_TINT)
					draw_rect(lip, Color(0, 0, 0, 0.3))
					draw_rect(Rect2(top.position, Vector2(TILE, 2)), Color(1, 1, 1, 0.16))
				_:
					_draw_tile(ground, rect, cell, 1.0)
					if sim.tile_at(cell + Vector2i(0, -1)) == "^":
						draw_rect(Rect2(rect.position, Vector2(TILE, 10)), Color(0, 0, 0, 0.28))
					draw_rect(rect, Color(0, 0, 0, 0.25), false, 1.0)


## Each tile texture spans 2x2 cells; pick the quarter by cell parity so neighbours connect.
## Tiles are tinted down so characters stay the brightest thing on screen.
func _draw_tile(t: Texture2D, dest: Rect2, cell: Vector2i, v_frac: float) -> void:
	var q := t.get_size() / 2.0
	var src := Rect2(Vector2(cell.x % 2, cell.y % 2) * q, Vector2(q.x, q.y * v_frac))
	draw_texture_rect_region(t, dest, src, TILE_TINT)


## Slow fog banks drifting across the harbour; purely decorative.
func _draw_fog() -> void:
	var board := Vector2(sim.cols, sim.rows) * TILE
	for i in 7:
		var speed := 9.0 + 5.0 * (i % 3)
		var span := board.x + 320.0
		var x := origin.x - 160.0 + fmod(i * 233.0 + _time * speed, span)
		var y := origin.y + 40.0 + fmod(i * 157.0, board.y - 80.0)
		var w := 150.0 + 40.0 * (i % 4)
		var fade := clampf(minf(x - origin.x, origin.x + board.x - x) / w, 0.0, 1.0)
		for k in 3:
			Draw.ellipse(self, Vector2(x, y), Vector2(w * (1.0 - k * 0.25), 34.0 * (1.0 - k * 0.25)), Color(0.78, 0.84, 0.95, 0.035 * fade))


func _draw_gate(p: Vector2) -> void:
	var t := ArtStyle.tex("props", "gate")
	if t != null:
		var pulse := 0.5 + 0.5 * sin(_time * 3.0)
		draw_circle(p, 42, Color(0.85, 0.27, 0.37, 0.10 + 0.08 * pulse), true, -1.0, true)
		Draw.sprite(self, t, p + Vector2(0, 38), ArtStyle.screen_size(t))
		return
	draw_circle(p, 30, Color(0.85, 0.27, 0.37, 0.25), true, -1.0, true)
	for i in 3:
		var a := _time * (1.5 + i * 0.6) + i * 2.0
		draw_arc(p, 14.0 + i * 7.0, a, a + 2.2, 16, Color("e0566e"), 3.0, true)
	draw_circle(p, 9, Color("2a0d16"), true, -1.0, true)


func _draw_lighthouse(p: Vector2) -> void:
	var pulse := 0.5 + 0.5 * sin(_time * 2.4)
	var ratio := float(sim.life) / float(sim.max_life)
	var t := ArtStyle.tex("props", "lighthouse")
	if t != null:
		var s := ArtStyle.screen_size(t)
		var feet := p + Vector2(0, 38)
		Draw.sprite(self, t, feet, s, false, Color.WHITE.lerp(Color(0.45, 0.47, 0.55), 1.0 - ratio))
		var lamp := feet - Vector2(0, s.y * 0.78)
		for i in 4:
			draw_circle(lamp, 40.0 - i * 8.0, Color(1.0, 0.8, 0.35, (0.04 + 0.04 * pulse) * ratio), true, -1.0, true)
		return
	for i in 4:
		draw_circle(p + Vector2(0, -8), 44.0 - i * 9.0, Color(0.95, 0.79, 0.3, (0.05 + 0.04 * pulse) * ratio + 0.02), true, -1.0, true)
	draw_rect(Rect2(p + Vector2(-10, -2), Vector2(20, 28)), Color("3a4554"))
	draw_colored_polygon(PackedVector2Array([p + Vector2(-12, -2), p + Vector2(12, -2), p + Vector2(8, -22), p + Vector2(-8, -22)]), Color("f2d16b").lerp(Color("555555"), 1.0 - ratio))
	draw_rect(Rect2(p + Vector2(-13, -28), Vector2(26, 7)), Color("4f8fd8"))


func _draw_path_flow() -> void:
	# Faint dots drifting along the route so the enemy direction reads at a glance.
	var spacing := 0.5
	var offset := fmod(_time * 0.8, spacing)
	var dist := offset
	var seg_start := 0.0
	for i in range(1, sim.path.size()):
		var a: Vector2 = sim.path[i - 1]
		var b: Vector2 = sim.path[i]
		var seg_len := a.distance_to(b)
		while dist <= seg_start + seg_len:
			var t := (dist - seg_start) / seg_len
			draw_circle(_tp(a.lerp(b, t)), 2.5, Color(1, 0.45, 0.5, 0.22), true, -1.0, true)
			dist += spacing
		seg_start += seg_len


func _draw_placement() -> void:
	if placing == "":
		return
	var glow := 0.16 + 0.08 * sin(_time * 6.0)
	for r in sim.rows:
		for c in sim.cols:
			var cell := Vector2i(c, r)
			if sim.cell_fits(placing, cell) and sim.unit_at(cell) == null:
				draw_rect(_cell_rect(cell).grow(-4), Color(0.45, 0.95, 0.65, glow))
	var d: Dictionary = GameData.UNITS[placing]
	if sim.deploy_block_reason(placing, hover_cell) == "":
		var p := _tp(Vector2(hover_cell))
		_draw_range(p, d)
		_draw_preview(p, placing)
		draw_rect(_cell_rect(hover_cell), Color.WHITE, false, 2.0)


func _draw_range(p: Vector2, d: Dictionary) -> void:
	var col := Color(d["color"])
	var r: float = float(d["range"]) * TILE
	draw_circle(p, r, Color(col, 0.12), true, -1.0, true)
	draw_arc(p, r, 0.0, TAU, 64, Color(col, 0.7), 2.0, true)


func _draw_actors() -> void:
	var list: Array = []
	# Units sort in front of enemies on the same row, so a blocker is never hidden
	# behind the big enemy it is holding.
	for u in sim.units:
		list.append([u.pos.y + 0.25, 0, u])
	for e in sim.enemies:
		list.append([e.pos.y + e.jitter.y, 1, e])
	for g in motion.ghosts:
		var o = g["obj"]
		list.append([o.pos.y + (o.jitter.y if g["enemy"] else 0.25), 2, g])
	list.sort_custom(func(a, b): return a[0] < b[0])
	for item in list:
		match item[1]:
			0:
				_draw_unit(item[2])
			1:
				_draw_enemy(item[2])
			2:
				_draw_ghost(item[2])


## Remembers horizontal facing so a unit moving straight up or down keeps its last side.
func _facing_left(obj, face: Vector2) -> bool:
	var key: int = obj.get_instance_id()
	if absf(face.x) > 0.3:
		_flip[key] = face.x < 0.0
	return _flip.get(key, false)


func _unit_feet(u) -> Vector2:
	return _tp(u.pos) + Vector2(0, UNIT_FEET)


func _enemy_feet(e) -> Vector2:
	return _tp(e.pos + e.jitter) + Vector2(0, float(e.def["size"]) * TILE * 0.8)


## Middle of an enemy's body, where hits and shots land.
func _enemy_center(e) -> Vector2:
	var t := ArtStyle.tex("enemies", e.type)
	if t == null:
		return _tp(e.pos + e.jitter)
	return _enemy_feet(e) - Vector2(0, ArtStyle.screen_size(t).y * 0.45)


## Where a unit's shot or heal leaves from: the bow, staff or lantern under its current pose.
func _unit_anchor(u) -> Vector2:
	var rig = Rig.find(u.id)
	if rig != null:
		var rp := motion.unit_rig(u, _time)
		return rig.anchor_point(_unit_feet(u), _facing_left(u, u.face), rig.sample(rp["layers"]), rp["g"])
	var t := ArtStyle.tex("units", u.id)
	if t == null:
		return _tp(u.pos) + Vector2(0, -26)
	return motion.unit_anchor(u, _unit_feet(u), ArtStyle.screen_size(t), _facing_left(u, u.face), _time)


## Draws a posed sprite with a ground shadow that shrinks as the body leaves the ground.
## Returns the y of the top of the sprite.
func _draw_puppet(t: Texture2D, feet: Vector2, size: Vector2, flip: bool, pose: Dictionary, shadow_w: float) -> float:
	var off: Vector2 = pose["offset"]
	var lift := clampf(-off.y / 30.0, 0.0, 1.0)
	var a: float = pose["alpha"]
	var shadow := Vector2(shadow_w, shadow_w * 0.3) * (1.0 - 0.35 * lift)
	Draw.ellipse(self, Vector2(feet.x + off.x, feet.y), shadow, Color(0, 0, 0, 0.42 * a * (1.0 - 0.5 * lift)))
	Puppet.draw(self, t, feet, size, flip, pose)
	return feet.y + off.y - size.y * float(pose["sy"])


## Draws a skeletal rig (see Rig) with the same ground shadow. Returns the y of its top.
func _draw_rig(rig, feet: Vector2, flip: bool, rp: Dictionary, shadow_w := 26.0) -> float:
	var g: Dictionary = rp["g"]
	var off: Vector2 = g["offset"]
	var lift := clampf(-off.y / 30.0, 0.0, 1.0)
	var shadow := Vector2(shadow_w, shadow_w * 0.3) * (1.0 - 0.35 * lift)
	Draw.ellipse(self, Vector2(feet.x + off.x, feet.y), shadow, Color(0, 0, 0, 0.42 * float(g["alpha"]) * (1.0 - 0.5 * lift)))
	rig.draw(self, feet, flip, rig.sample(rp["layers"]), g)
	return feet.y + off.y - rig.height * float(g["sy"])


func _draw_unit(u) -> void:
	var p := _tp(u.pos)
	var t := ArtStyle.tex("units", u.id)
	var pose := motion.unit_pose(u, _time)
	var rig = Rig.find(u.id)
	var top: float
	if rig != null or t != null:
		if rig != null:
			top = _draw_rig(rig, _unit_feet(u), _facing_left(u, u.face), motion.unit_rig(u, _time))
		else:
			top = _draw_puppet(t, _unit_feet(u), ArtStyle.screen_size(t), _facing_left(u, u.face), pose, 26.0)
		var glow := motion.unit_glow(u)
		if glow > 0.0:
			# The staff orb or lantern brightens while the spell gathers.
			var at := _unit_anchor(u)
			var c := Color(u.def["color"]).lightened(0.4)
			for i in 3:
				draw_circle(at, (6.0 + i * 6.0) * (0.6 + 0.4 * glow), Color(c, 0.22 * glow / (i + 1)), true, -1.0, true)
			draw_circle(at, 3.5 * glow, Color(1, 1, 1, 0.8 * glow), true, -1.0, true)
	else:
		top = _draw_glyph_body(p + pose["offset"], u.id, 1.0, pose["alpha"])
		if pose["flash"] > 0.0:
			draw_circle(p + pose["offset"], 25.0, Color(1, 1, 1, 0.55), true, -1.0, true)
	var ratio: float = u.hp / u.max_hp
	Draw.bar(self, p + Vector2(-26, 30), 52, 6, ratio, Draw.hp_color(ratio))
	var cap: int = u.block_capacity()
	for i in cap:
		var pip := Vector2(p.x - (cap - 1) * 5.0 + i * 10.0, top - 8.0)
		if i < u.blocked.size():
			draw_circle(pip, 3.5, Color("ffd36b"), true, -1.0, true)
		else:
			draw_circle(pip, 3.5, Color(1, 1, 1, 0.5), false, 1.5, true)


## The placement preview: the unit idling, half transparent, on the hovered cell.
func _draw_preview(p: Vector2, id: String) -> void:
	var rig = Rig.find(id)
	if rig != null:
		var rp := motion.preview_rig(_time)
		rp["g"]["alpha"] = 0.6
		_draw_rig(rig, p + Vector2(0, UNIT_FEET), false, rp)
		return
	var t := ArtStyle.tex("units", id)
	if t == null:
		_draw_glyph_body(p, id, 1.0, 0.6)
		return
	var pose := motion.preview_pose(id, _time)
	pose["alpha"] = 0.6
	_draw_puppet(t, p + Vector2(0, UNIT_FEET), ArtStyle.screen_size(t), false, pose, 26.0)


## Grey-box unit: a coloured disc with the unit's glyph. Returns the y of its top.
func _draw_glyph_body(p: Vector2, id: String, pop: float, alpha: float) -> float:
	var d: Dictionary = GameData.UNITS[id]
	var col := Color(d["color"])
	var r := 25.0 * pop
	Draw.ellipse(self, p + Vector2(0, 22), Vector2(22, 7), Color(0, 0, 0, 0.35 * alpha))
	draw_circle(p, r + 3.0, Color(col.darkened(0.5), alpha), true, -1.0, true)
	draw_circle(p, r, Color(col, alpha), true, -1.0, true)
	draw_circle(p + Vector2(-7, -8) * pop, r * 0.35, Color(1, 1, 1, 0.2 * alpha), true, -1.0, true)
	Draw.text_c(self, p, d["glyph"], int(26 * pop), Color(1, 1, 1, alpha), 4, col.darkened(0.6))
	return p.y - r


func _draw_enemy(e) -> void:
	var pose := motion.enemy_pose(e, _time)
	var t := ArtStyle.tex("enemies", e.type)
	if t == null:
		_draw_enemy_greybox(e, pose)
		return
	var r: float = float(e.def["size"]) * TILE
	var feet := _enemy_feet(e)
	var rig = Rig.find(e.type)
	var top: float
	if rig != null:
		top = _draw_rig(rig, feet, _facing_left(e, e.face), motion.enemy_rig(e, _time), r * 0.9)
	else:
		top = _draw_puppet(t, feet, ArtStyle.screen_size(t), _facing_left(e, e.face), pose, r * 0.9)
	if e.hp < e.max_hp:
		var ratio: float = e.hp / e.max_hp
		Draw.bar(self, Vector2(feet.x - 22.0, top - 8.0), 44.0, 4, ratio, Color("ef5b5b"))


func _draw_ghost(g: Dictionary) -> void:
	var o = g["obj"]
	var pose := motion.ghost_pose(g, _time)
	if g["enemy"]:
		var t := ArtStyle.tex("enemies", o.type)
		var shadow_w: float = float(o.def["size"]) * TILE * 0.9
		var erig = Rig.find(o.type)
		if erig != null:
			_draw_rig(erig, _enemy_feet(o), _facing_left(o, o.face), motion.ghost_rig(g, _time), shadow_w)
		elif t != null:
			_draw_puppet(t, _enemy_feet(o), ArtStyle.screen_size(t), _facing_left(o, o.face), pose, shadow_w)
		return
	var rig = Rig.find(o.id)
	if rig != null:
		_draw_rig(rig, _unit_feet(o), _facing_left(o, o.face), motion.ghost_rig(g, _time))
		return
	var tu := ArtStyle.tex("units", o.id)
	if tu != null:
		_draw_puppet(tu, _unit_feet(o), ArtStyle.screen_size(tu), _facing_left(o, o.face), pose, 26.0)


func _draw_enemy_greybox(e, pose: Dictionary) -> void:
	var col := Color(e.def["color"])
	var r: float = float(e.def["size"]) * TILE
	var p: Vector2 = _tp(e.pos + e.jitter) + pose["offset"]
	Draw.ellipse(self, _tp(e.pos + e.jitter) + Vector2(0, r * 0.8), Vector2(r * 0.9, r * 0.3), Color(0, 0, 0, 0.35))
	match e.def["shape"]:
		"hound":
			Draw.ellipse(self, p, Vector2(r * 1.25, r * 0.85), col.darkened(0.4))
			Draw.ellipse(self, p, Vector2(r * 1.15, r * 0.75), col)
			draw_circle(p + e.face * r * 0.95, r * 0.62, col.lightened(0.08), true, -1.0, true)
		"brute":
			draw_circle(p, r + 3.0, col.darkened(0.5), true, -1.0, true)
			draw_circle(p, r, col, true, -1.0, true)
			draw_arc(p, r - 2.0, PI * 1.1, PI * 1.9, 16, Color("a7b0c2"), 6.0, true)
			draw_arc(p, r - 2.0, PI * 0.15, PI * 0.85, 16, Color("7d8699"), 5.0, true)
		_:
			draw_circle(p, r + 2.0, col.darkened(0.45), true, -1.0, true)
			draw_circle(p, r, col, true, -1.0, true)
			draw_circle(p + Vector2(-r * 0.3, -r * 0.35), r * 0.4, Color(1, 1, 1, 0.12), true, -1.0, true)
	var eye_base: Vector2 = p + e.face * r * 0.35 + (e.face * r * 0.95 if e.def["shape"] == "hound" else Vector2.ZERO)
	var side := Vector2(-e.face.y, e.face.x) * r * 0.3
	for s in [-1.0, 1.0]:
		var eye: Vector2 = eye_base + side * s
		draw_circle(eye, r * 0.17, Color("f4f0ff"), true, -1.0, true)
		draw_circle(eye + e.face * r * 0.06, r * 0.08, Color("1a1024"), true, -1.0, true)
	if pose["flash"] > 0.0:
		draw_circle(p, r + 2.0, Color(1, 1, 1, 0.6), true, -1.0, true)
	if e.hp < e.max_hp:
		var ratio: float = e.hp / e.max_hp
		Draw.bar(self, p + Vector2(-r, -r - 12), r * 2.0, 4, ratio, Color("ef5b5b"))


func _draw_fx() -> void:
	for f in _fx:
		if f["t"] < 0.0:
			continue  # still waiting to start
		var k: float = f["t"] / f["d"]
		var c: Color = f.get("c", Color.WHITE)
		match f["k"]:
			"ring":
				draw_arc(f["p"], lerpf(f["r0"], f["r1"], k), 0.0, TAU, 32, Color(c, 1.0 - k), 3.0, true)
			"text":
				var pos: Vector2 = f["p"] + Vector2(0, -36.0 * k)
				Draw.text_c(self, pos, f["s"], f["z"], Color(c, 1.0 - k * k), 4)
			"line":
				draw_line(f["a"], f["b"], Color(c, 1.0 - k), f["w"], true)
			"orb":
				# Lantern flame with a fading trail.
				for i in range(3, -1, -1):
					var at: Vector2 = f["a"].lerp(f["b"], maxf(k - i * 0.07, 0.0))
					var fade := 1.0 - i * 0.25
					draw_circle(at, 11.0 * fade, Color(c, 0.22 * fade), true, -1.0, true)
					draw_circle(at, 5.5 * fade, Color(c.lightened(0.4), fade), true, -1.0, true)
			"arrow":
				var dir: Vector2 = (f["b"] - f["a"]).normalized()
				var tip: Vector2 = f["a"].lerp(f["b"], k)
				var tail: Vector2 = tip - dir * 16.0
				var side := Vector2(-dir.y, dir.x) * 4.0
				draw_line(tail, tip, Color(Draw.INK, 0.8), 4.0, true)
				draw_line(tail, tip, c, 2.0, true)
				draw_colored_polygon(PackedVector2Array([tip + dir * 5.0, tip - dir * 3.0 + side, tip - dir * 3.0 - side]), c)
			"slash":
				# Two brush strokes: a dark ink underlay and the unit's colour on top.
				var ang: float = f["ang"]
				var r := 18.0 + 10.0 * k
				draw_arc(f["p"], r, ang - 1.4, ang + 1.4, 14, Color(Draw.INK, 0.6 * (1.0 - k)), 7.0, true)
				draw_arc(f["p"], r, ang - 1.3, ang + 1.3, 14, Color(c, 1.0 - k), 4.0, true)
				draw_arc(f["p"], r - 7.0, ang - 0.9, ang + 0.9, 10, Color(1, 1, 1, 0.8 * (1.0 - k)), 2.0, true)
			"spark":
				draw_circle(f["p"] + f["v"] * f["t"], 4.0 * (1.0 - k), c, true, -1.0, true)
			"puff":
				var at: Vector2 = f["p"] + f["v"] * f["t"] * (1.0 - 0.5 * k)
				draw_circle(at, f["r"] * (0.6 + 0.9 * k), Color(c, c.a * (1.0 - k) * (1.0 - k)), true, -1.0, true)
			"swing":
				# The blade's path: a crescent that is thick and bright at the leading edge.
				var pts := PackedVector2Array()
				var n := 14
				var lead := 1.0 - k * 0.35
				for i in n + 1:
					var th := deg_to_rad(lerpf(f["a0"], f["a1"], float(i) / n * lead))
					pts.append(f["p"] + Vector2(sin(th) * f["f"], -cos(th)) * f["r"])
				for i in n:
					var w := (float(i) / n) * 7.0 * (1.0 - k) + 0.5
					draw_line(pts[i], pts[i + 1], Color(Draw.INK, 0.35 * (1.0 - k)), w + 3.0, true)
				for i in n:
					var w := (float(i) / n) * 6.0 * (1.0 - k) + 0.5
					draw_line(pts[i], pts[i + 1], Color(c.lerp(Color.WHITE, float(i) / n), (0.3 + 0.7 * float(i) / n) * (1.0 - k)), w, true)
			"impact":
				# A short white star where the blow lands.
				for i in 4:
					var dir := Vector2.from_angle(f["ang"] + i * TAU / 4.0)
					draw_line(f["p"] + dir * (4.0 + 10.0 * k), f["p"] + dir * (9.0 + 16.0 * k), Color(1, 1, 0.92, 1.0 - k), 3.0 * (1.0 - k) + 1.0, true)


func _draw_selection() -> void:
	if selected == null:
		return
	var p := _tp(selected.pos)
	_draw_range(p, selected.def)
	draw_arc(p, 32, 0.0, TAU, 32, Color.WHITE, 2.0, true)
