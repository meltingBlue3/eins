extends RefCounted
## View-side animation for units and enemies. Reads sim state, drains the same events as
## BattleScreen, and turns them into Puppet poses: idle breathing, walk cycles, attack
## wind-up and strike, hurt reactions, the deploy drop, and short "ghost" exits that keep
## drawing an actor after the sim has dropped it. Never writes to the sim.
##
## Two clocks: `rt` (real time) drives idle loops so they stay calm at 2x speed;
## `clock` (sim time) drives everything tied to game events, so a wind-up always ends
## exactly when the sim lands the hit.

const Puppet = preload("res://scripts/anim/puppet.gd")

## How each unit fights. `windup` (sim seconds) is read off the sim's attack timer.
## `anchor` is where shots leave the art (unflipped, 0..1, v = 1 at the feet).
## For rigged units, `pull` and `lunge` (px) move the whole body back during the wind-up and
## forward on the strike: a step into a melee hit, a small recoil when a bow is loosed.
const UNIT_STYLE := {
	"blade": {"act": "slash", "windup": 0.32, "anchor": Vector2(0.92, 0.66), "breath": 1.0, "wave": 1.0, "pull": 4.0, "lunge": 14.0},
	"warden": {"act": "bash", "windup": 0.24, "anchor": Vector2(0.80, 0.45), "breath": 0.7, "wave": 0.6, "pull": 3.0, "lunge": 10.0},
	"archer": {"act": "draw", "windup": 0.30, "anchor": Vector2(0.86, 0.38), "breath": 1.0, "wave": 1.3, "pull": 1.0, "lunge": -3.0},
	"caster": {"act": "cast", "windup": 0.42, "anchor": Vector2(0.86, 0.09), "breath": 1.0, "wave": 1.8, "pull": 0.0, "lunge": 4.0},
	"medic": {"act": "heal", "windup": 0.34, "anchor": Vector2(0.87, 0.62), "breath": 1.0, "wave": 1.2, "pull": 0.0, "lunge": 2.0},
}
## How each enemy moves. `stride` is tiles travelled per hop / bound / step.
const ENEMY_STYLE := {
	"slime": {"gait": "hop", "stride": 0.42, "windup": 0.32, "wave": 2.4},
	"hound": {"gait": "gallop", "stride": 0.36, "windup": 0.22, "wave": 1.6},
	"brute": {"gait": "stomp", "stride": 0.50, "windup": 0.55, "wave": 1.4},
}

const STRIKE := 0.30
const RIG_STRIKE := 0.45  # rig strike clips run longer: follow-through, then settle
const HURT := 0.22
const HIT := 0.18
const DROP := 0.16
const LAND := 0.32
const SPAWN := 0.45
const GHOST := {"dissolve": 0.6, "fall": 0.9, "retreat": 0.5, "leak": 0.35}

var clock := 0.0
var ghosts: Array = []  # {obj, mode, t0, d, enemy}: actors the sim dropped, still playing their exit
var footfalls: Array = []  # enemies whose foot came down this frame (the screen adds dust)
var _st := {}  # uid -> per-actor animation state


func update(sim, dt: float) -> void:
	clock += dt
	footfalls.clear()
	var seen := {}
	for e in sim.enemies:
		var s := _state(e)
		s["walk"] += (e.pos - s["last"]).length()
		s["last"] = e.pos
		var step := int(s["walk"] / float(_enemy_style(e)["stride"]))
		if step != s["step"]:
			s["step"] = step
			footfalls.append(e)
		seen[e.uid] = true
	for u in sim.units:
		_state(u)
		seen[u.uid] = true
	ghosts = ghosts.filter(func(g): return clock - g["t0"] < g["d"])
	for g in ghosts:
		seen[g["obj"].uid] = true
	for key in _st.keys():
		if not seen.has(key):
			_st.erase(key)


## `delay` holds a reaction back until a projectile in flight actually arrives.
func on_event(ev: Dictionary, delay := 0.0) -> void:
	match ev["type"]:
		"deploy":
			_state(ev["unit"])["born"] = clock
		"spawn":
			_state(ev["enemy"])["born"] = clock
		"attack", "heal":
			_state(ev["unit"])["atk"] = clock
		"hit":
			_state(ev["enemy"])["hurt"] = clock + delay
		"hurt":
			_state(ev["unit"])["hurt"] = clock
			if ev.get("by") != null:
				_state(ev["by"])["atk"] = clock
		"kill":
			_ghost(ev["enemy"], "dissolve", delay)
		"unit_down":
			_ghost(ev["unit"], "fall")
		"retreat":
			_ghost(ev["unit"], "retreat")
		"leak":
			_ghost(ev["enemy"], "leak")


# --- Poses -----------------------------------------------------------------

func unit_pose(u, rt: float) -> Dictionary:
	var s := _state(u)
	var st: Dictionary = UNIT_STYLE.get(u.id, UNIT_STYLE["blade"])
	var p := Puppet.rest()
	_idle(p, s["phase"], rt, st["breath"], st["wave"])
	# Wind-up runs off the sim's own attack timer, but only while the unit is fighting.
	var wind: float = st["windup"]
	if u.atk_timer > 0.0 and u.atk_timer < wind and clock - s["atk"] < float(u.def["interval"]) + 0.5:
		_unit_windup(p, st["act"], _smooth(1.0 - u.atk_timer / wind), u.face)
	var t_atk: float = clock - s["atk"]
	if t_atk < STRIKE:
		_unit_strike(p, st["act"], _snap(t_atk / STRIKE), u.face)
	_hurt(p, clock - s["hurt"], u.face)
	_drop_in(p, clock - s["born"])
	return p


## For a unit with a skeletal rig: the clips to play as [clip, time, weight] layers, plus the
## whole-body pose `g` (lunge, knock-back, drop-in, flashes). The clips replace the
## procedural lean and squash; `windup` is sampled by progress 0..1, the rest by seconds.
func unit_rig(u, rt: float) -> Dictionary:
	var s := _state(u)
	var st: Dictionary = UNIT_STYLE.get(u.id, UNIT_STYLE["blade"])
	var g := Puppet.rest()
	var layers := []
	var idle_w := 1.0
	var wind: float = st["windup"]
	if u.atk_timer > 0.0 and u.atk_timer < wind and clock - s["atk"] < float(u.def["interval"]) + 0.5:
		var k: float = 1.0 - u.atk_timer / wind
		layers.append(["windup", k, 1.0])
		idle_w = 1.0 - _smooth(k * 3.0)
		g["offset"] -= u.face * float(st["pull"]) * _smooth(k)
	var t_atk: float = clock - s["atk"]
	if t_atk < RIG_STRIKE:
		layers.append(["strike", t_atk, 1.0])
		idle_w = minf(idle_w, _smooth(t_atk / RIG_STRIKE))
		if t_atk < STRIKE:
			g["offset"] += u.face * float(st["lunge"]) * _snap(t_atk / STRIKE)
	layers.push_front(["idle", rt + s["phase"], idle_w])
	var t_hurt: float = clock - s["hurt"]
	if t_hurt >= 0.0 and t_hurt < HURT:
		layers.append(["hurt", t_hurt, 1.0])
		var kh := 1.0 - t_hurt / HURT
		g["offset"] -= u.face * 4.0 * kh
		if t_hurt < 0.08:
			g["flash"] = 0.22
			g["flash_c"] = Color(1.0, 0.4, 0.35)
	var born: float = clock - s["born"]
	_drop_in(g, born)
	if born >= DROP and born < DROP + LAND:
		layers.append(["land", born - DROP, 1.0])
	return {"g": g, "layers": layers}


func preview_rig(rt: float) -> Dictionary:
	return {"g": Puppet.rest(), "layers": [["idle", rt, 1.0]]}


## For an enemy with a skeletal rig, like unit_rig. On the move it plays "walk" by distance
## travelled, one clip second per stride, so a foot lands on every whole second: in step with
## the footfall dust. Held by a blocker it idles, winds up and swings.
func enemy_rig(e, rt: float) -> Dictionary:
	var s := _state(e)
	var st := _enemy_style(e)
	var g := Puppet.rest()
	var layers := []
	if e.blocker == null:
		layers.append(["walk", s["walk"] / float(st["stride"]), 1.0])
	else:
		var idle_w := 1.0
		var wind: float = st["windup"]
		if e.atk_timer < wind:
			var k: float = 1.0 - maxf(e.atk_timer, 0.0) / wind
			layers.append(["windup", k, 1.0])
			idle_w = 1.0 - _smooth(k * 3.0)
			g["offset"] -= e.face * 3.0 * _smooth(k)
		var t_atk: float = clock - s["atk"]
		if t_atk < RIG_STRIKE:
			layers.append(["strike", t_atk, 1.0])
			idle_w = minf(idle_w, _smooth(t_atk / RIG_STRIKE))
			if t_atk < STRIKE:
				g["offset"] += e.face * 10.0 * _snap(t_atk / STRIKE)
		layers.push_front(["idle", rt + s["phase"], idle_w])
	var since: float = clock - s["hurt"]
	if since >= 0.0 and since < HIT:
		layers.append(["hurt", since, 1.0])
		g["offset"] -= e.face * 4.0 * (1.0 - since / HIT)
		if since < 0.07:
			g["flash"] = 0.5
			g["flash_c"] = Color.WHITE
	_spawn_in(g, clock - s["born"])
	return {"g": g, "layers": layers}


## A rigged actor's exit: the whole-body ghost pose plus a clip. A unit crumples as it falls;
## a fog beast slumps while it pales and boils away.
func ghost_rig(g: Dictionary, rt: float) -> Dictionary:
	var gp := ghost_pose(g, rt)
	var t: float = clock - g["t0"]
	match g["mode"]:
		"fall":
			gp["tilt"] *= 0.4
			gp["sy"] = lerpf(1.0, gp["sy"], 0.3)
			return {"g": gp, "layers": [["down", maxf(t, 0.0), 1.0]]}
		"dissolve":
			# A rig cannot ripple like the mesh, so it stretches less and lets the clip slump it.
			gp["sy"] = lerpf(1.0, gp["sy"], 0.5)
			gp["sx"] = lerpf(1.0, gp["sx"], 0.5)
			return {"g": gp, "layers": [["idle", rt, 1.0], ["down", maxf(t, 0.0), 1.0]]}
	return {"g": gp, "layers": [["idle", rt, 1.0]]}


## Idle pose for something that isn't on the field yet (the placement preview).
func preview_pose(id: String, rt: float) -> Dictionary:
	var st: Dictionary = UNIT_STYLE.get(id, UNIT_STYLE["blade"])
	var p := Puppet.rest()
	_idle(p, 0.0, rt, st["breath"], st["wave"])
	return p


func enemy_pose(e, rt: float) -> Dictionary:
	var s := _state(e)
	var st := _enemy_style(e)
	var p := Puppet.rest()
	p["wave"] = st["wave"]
	p["wave_t"] = rt * TAU / 1.3 + s["phase"]
	if e.blocker == null:
		_gait(p, st["gait"], s["walk"] / float(st["stride"]) * PI)
	else:
		var b := sin(rt * TAU / 1.6 + s["phase"])
		p["sy"] *= 1.0 + 0.025 * b
		p["sx"] *= 1.0 - 0.012 * b
		var wind: float = st["windup"]
		if e.atk_timer < wind:
			_enemy_windup(p, _smooth(1.0 - maxf(e.atk_timer, 0.0) / wind))
	var t_atk: float = clock - s["atk"]
	if t_atk < STRIKE:
		_enemy_strike(p, _snap(t_atk / STRIKE), e.face)
	_hit(p, clock - s["hurt"], e.face)
	_spawn_in(p, clock - s["born"])
	return p


func ghost_pose(g: Dictionary, rt: float) -> Dictionary:
	var p := Puppet.rest()
	var obj = g["obj"]
	var t: float = clock - g["t0"]
	if t < 0.0:
		# The killing shot is still in flight: keep standing, gently swaying.
		p["wave"] = 1.5
		p["wave_t"] = rt * TAU / 1.3
		return p
	var k := clampf(t / float(g["d"]), 0.0, 1.0)
	match g["mode"]:
		"dissolve":
			# The fog beast loses its shape and boils off as pale mist.
			p["wave"] = 2.0 + 12.0 * k
			p["wave_t"] = rt * 16.0
			p["sy"] = 1.0 + 0.45 * k
			p["sx"] = 1.0 - 0.5 * k
			p["offset"] = Vector2(0, -18.0 * k)
			p["flash"] = 0.7 if t < 0.07 else 0.35 + 0.55 * k
			p["flash_c"] = Color(0.88, 0.86, 1.0)
			p["alpha"] = 1.0 - pow(k, 1.3)
		"fall":
			# Staggers back, then sinks into lamplight and is carried off.
			var k1 := clampf(k / 0.25, 0.0, 1.0)
			var k2 := clampf((k - 0.2) / 0.8, 0.0, 1.0)
			p["tilt"] = -0.2 * sin(k1 * PI * 0.5)
			p["offset"] = -obj.face * 6.0 * k1
			p["sy"] = 1.0 - 0.3 * k2
			p["sx"] = 1.0 + 0.08 * k2
			p["tint"] = Color.WHITE.lerp(Color(0.6, 0.62, 0.7), k1)
			p["flash"] = 0.85 * k2
			p["flash_c"] = Color(1.0, 0.9, 0.7)
			p["alpha"] = 1.0 - pow(k2, 1.6)
		"retreat":
			p["offset"] = Vector2(0, -34.0 * k * k)
			p["sy"] = 1.0 + 0.1 * k
			p["sx"] = 1.0 - 0.25 * k
			p["flash"] = 0.9 * k
			p["flash_c"] = Color(1.0, 0.86, 0.5)
			p["alpha"] = 1.0 - k * k
		"leak":
			p["sx"] = 1.0 - 0.6 * k
			p["sy"] = 1.0 - 0.6 * k
			p["flash"] = 0.8
			p["flash_c"] = Color(1.0, 0.3, 0.3)
			p["alpha"] = 1.0 - k
	return p


## Where a unit's shots leave from, under its current pose.
func unit_anchor(u, feet: Vector2, size: Vector2, flip: bool, rt: float) -> Vector2:
	var st: Dictionary = UNIT_STYLE.get(u.id, UNIT_STYLE["blade"])
	return Puppet.point(feet, size, flip, unit_pose(u, rt), st["anchor"])


func unit_glow(u) -> float:
	var s := _state(u)
	var st: Dictionary = UNIT_STYLE.get(u.id, UNIT_STYLE["blade"])
	if st["act"] != "cast" and st["act"] != "heal":
		return 0.0
	var glow := 0.0
	var wind: float = st["windup"]
	if u.atk_timer > 0.0 and u.atk_timer < wind and clock - s["atk"] < float(u.def["interval"]) + 0.5:
		glow = 1.0 - u.atk_timer / wind
	var t_atk: float = clock - s["atk"]
	if t_atk < STRIKE:
		glow = maxf(glow, 1.0 - t_atk / STRIKE)
	return glow


# --- Pieces ----------------------------------------------------------------

func _idle(p: Dictionary, phase: float, rt: float, breath: float, wave: float) -> void:
	var b := sin(rt * TAU / 2.4 + phase)
	p["sy"] *= 1.0 + 0.025 * breath * b
	p["sx"] *= 1.0 - 0.012 * breath * b
	p["lean"] += 1.2 * sin(rt * TAU / 3.6 + phase * 1.7)
	p["wave"] = wave
	p["wave_t"] = rt * TAU / 1.7 + phase


func _unit_windup(p: Dictionary, act: String, k: float, face: Vector2) -> void:
	match act:
		"slash":
			p["lean"] -= 9.0 * k
			p["tilt"] -= 0.08 * k
			p["offset"] -= face * 4.0 * k
			p["sy"] *= 1.0 - 0.04 * k
			p["sx"] *= 1.0 + 0.02 * k
		"bash":
			p["lean"] -= 4.0 * k
			p["offset"] -= face * 2.0 * k
			p["sy"] *= 1.0 - 0.07 * k
			p["sx"] *= 1.0 + 0.04 * k
		"draw":
			p["lean"] -= 6.0 * k
			p["tilt"] -= 0.06 * k
			p["sx"] *= 1.0 - 0.03 * k
			p["sy"] *= 1.0 + 0.02 * k
		"cast":
			p["offset"] += Vector2(0, -(6.0 * k))
			p["sy"] *= 1.0 + 0.04 * k
			p["wave"] += 2.5 * k
		"heal":
			p["offset"] += Vector2(0, -(5.0 * k))
			p["lean"] -= 2.0 * k
			p["sy"] *= 1.0 + 0.04 * k
			p["wave"] += 1.0 * k


func _unit_strike(p: Dictionary, act: String, a: float, face: Vector2) -> void:
	match act:
		"slash":
			p["offset"] += face * 16.0 * a
			p["lean"] += 15.0 * a
			p["tilt"] += 0.09 * a
			p["sx"] *= 1.0 + 0.08 * a
			p["sy"] *= 1.0 - 0.05 * a
		"bash":
			p["offset"] += face * 12.0 * a
			p["lean"] += 8.0 * a
			p["sx"] *= 1.0 + 0.06 * a
			p["sy"] *= 1.0 - 0.03 * a
		"draw":
			p["offset"] -= face * 2.0 * a
			p["lean"] += 2.5 * a
			p["sx"] *= 1.0 + 0.03 * a
		"cast":
			p["offset"] += face * 4.0 * a
			p["lean"] += 7.0 * a
			p["sy"] *= 1.0 - 0.04 * a
		"heal":
			p["lean"] += 4.0 * a
			p["sy"] *= 1.0 - 0.05 * a


func _hurt(p: Dictionary, since: float, face: Vector2) -> void:
	if since < 0.0 or since >= HURT:
		return
	var k := 1.0 - since / HURT
	p["offset"] += -face * 4.0 * k + Vector2(sin(since * 90.0) * 1.5 * k, 0)
	p["tilt"] -= 0.06 * k
	p["sy"] *= 1.0 - 0.05 * k
	p["sx"] *= 1.0 + 0.03 * k
	if since < 0.08:
		p["flash"] = 0.35
		p["flash_c"] = Color(1.0, 0.4, 0.35)


func _drop_in(p: Dictionary, since: float) -> void:
	if since < DROP:
		var k := since / DROP
		p["offset"] += Vector2(0, -(56.0 * (1.0 - k * k)))
		p["alpha"] *= clampf(k * 2.0, 0.0, 1.0)
		p["sy"] *= 1.08
		p["sx"] *= 0.94
	elif since < DROP + LAND:
		var k := (since - DROP) / LAND
		var d := exp(-5.0 * k) * cos(k * PI * 2.5)  # damped spring: squash, overshoot, settle
		p["sy"] *= 1.0 - 0.16 * d
		p["sx"] *= 1.0 + 0.12 * d


func _gait(p: Dictionary, gait: String, ph: float) -> void:
	var lift := absf(sin(ph))
	match gait:
		"hop":
			var g := pow(1.0 - lift, 3.0)
			p["offset"] += Vector2(0, -(9.0 * lift))
			p["sy"] *= 1.0 + 0.08 * lift - 0.14 * g
			p["sx"] *= 1.0 - 0.05 * lift + 0.12 * g
			p["lean"] += 2.0
		"gallop":
			p["offset"] += Vector2(0, -(5.0 * lift))
			p["tilt"] -= 0.08 * sin(ph * 2.0)
			p["sx"] *= 1.0 + 0.06 * lift
			p["lean"] += 3.0
		"stomp":
			var g := pow(1.0 - lift, 6.0)
			p["offset"] += Vector2(0, -(3.0 * lift))
			p["tilt"] += 0.045 * sin(ph)
			p["lean"] += 1.5 * sin(ph)
			p["sy"] *= 1.0 - 0.05 * g
			p["sx"] *= 1.0 + 0.03 * g


func _enemy_windup(p: Dictionary, k: float) -> void:
	p["lean"] -= 8.0 * k
	p["tilt"] -= 0.06 * k
	p["offset"] += Vector2(0, -(2.0 * k))
	p["sy"] *= 1.0 + 0.06 * k


func _enemy_strike(p: Dictionary, a: float, face: Vector2) -> void:
	p["offset"] += face * 12.0 * a
	p["lean"] += 10.0 * a
	p["tilt"] += 0.06 * a
	p["sx"] *= 1.0 + 0.08 * a
	p["sy"] *= 1.0 - 0.06 * a


func _hit(p: Dictionary, since: float, face: Vector2) -> void:
	if since < 0.0 or since >= HIT:
		return
	var k := 1.0 - since / HIT
	p["offset"] -= face * 4.0 * k
	p["sy"] *= 1.0 - 0.07 * k
	p["sx"] *= 1.0 + 0.05 * k
	if since < 0.07:
		p["flash"] = 0.5
		p["flash_c"] = Color.WHITE


func _spawn_in(p: Dictionary, since: float) -> void:
	if since >= SPAWN:
		return
	var k := since / SPAWN
	p["sy"] *= lerpf(0.25, 1.0, _back(k))
	p["alpha"] *= clampf(k * 1.6, 0.0, 1.0)
	p["wave"] += 5.0 * (1.0 - k)


# --- Helpers ---------------------------------------------------------------

func _state(obj) -> Dictionary:
	var s = _st.get(obj.uid)
	if s == null:
		s = {"phase": fmod(float(obj.uid) * 2.399, TAU), "born": clock, "atk": -99.0, "hurt": -99.0,
			"walk": 0.0, "last": obj.pos, "step": 0}
		_st[obj.uid] = s
	return s


func _enemy_style(e) -> Dictionary:
	return ENEMY_STYLE.get(e.type, ENEMY_STYLE["slime"])


func _ghost(obj, mode: String, delay := 0.0) -> void:
	_state(obj)
	ghosts.append({"obj": obj, "mode": mode, "t0": clock + delay, "d": GHOST[mode], "enemy": mode in ["dissolve", "leak"]})


## Fast in, slow out: the hit lands in the first 15% and the body eases back.
static func _snap(k: float) -> float:
	return k / 0.15 if k < 0.15 else pow(1.0 - (k - 0.15) / 0.85, 2.0)


static func _smooth(k: float) -> float:
	k = clampf(k, 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)


## Ease-out with a small overshoot.
static func _back(k: float) -> float:
	var c := 1.70158
	var x := k - 1.0
	return 1.0 + (c + 1.0) * x * x * x + c * x * x
