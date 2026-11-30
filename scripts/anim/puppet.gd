extends RefCounted
## Draws one still sprite as a bendable grid, so a single picture can breathe, lean,
## squash, bob and wobble. The feet row stays pinned to the ground; bending grows
## towards the head, which is what keeps it from reading as a flat card sliding around.
##
## A pose is a plain Dictionary (see `rest()`); every key is optional:
##   offset   Vector2  whole-body move in screen px (lunges, hops, knock-back)
##   sx, sy   float    squash / stretch about the feet
##   lean     float    px the head moves forward (towards facing); the body curves to follow
##   tilt     float    radians of rigid rotation about the feet, forward-positive
##   wave     float    px of secondary wobble (hair, cloth, mist edges)
##   wave_t   float    phase of that wobble
##   alpha    float    opacity
##   tint     Color    multiply colour
##   flash    float    0..1 strength of a flat-colour overlay (hit flash, dissolve)
##   flash_c  Color    overlay colour

const COLS := 4
const ROWS := 8

static var _silhouettes := {}  # texture RID -> white copy with the same alpha


static func rest() -> Dictionary:
	return {"offset": Vector2.ZERO, "sx": 1.0, "sy": 1.0, "lean": 0.0, "tilt": 0.0,
		"wave": 0.0, "wave_t": 0.0, "alpha": 1.0, "tint": Color.WHITE, "flash": 0.0, "flash_c": Color.WHITE}


## Draws `t` standing on `feet` at screen `size`, posed by `p`. Units are drawn facing right
## in their source art; `flip` mirrors them.
static func draw(ci: CanvasItem, t: Texture2D, feet: Vector2, size: Vector2, flip: bool, p: Dictionary) -> void:
	var alpha: float = p.get("alpha", 1.0)
	if alpha <= 0.0:
		return
	var pts := PackedVector2Array()
	var uvs := PackedVector2Array()
	pts.resize((COLS + 1) * (ROWS + 1))
	uvs.resize(pts.size())
	for j in ROWS + 1:
		var v := float(j) / ROWS
		for i in COLS + 1:
			var u := float(i) / COLS
			var k := j * (COLS + 1) + i
			pts[k] = point(feet, size, flip, p, Vector2(u, v))
			uvs[k] = Vector2(u, v)  # point() already mirrors x when flipped
	var tint: Color = p.get("tint", Color.WHITE)
	_emit(ci, t, pts, uvs, Color(tint, tint.a * alpha))
	var flash: float = p.get("flash", 0.0)
	if flash > 0.0:
		var c: Color = p.get("flash_c", Color.WHITE)
		_emit(ci, silhouette(t), pts, uvs, Color(c, c.a * flash * alpha))


## Where the sprite-space point `uv` (0..1, unflipped art, v=1 at the feet) lands on screen
## under pose `p`. Used for the mesh itself and for anchors such as a staff tip.
static func point(feet: Vector2, size: Vector2, flip: bool, p: Dictionary, uv: Vector2) -> Vector2:
	var f := -1.0 if flip else 1.0
	var h := 1.0 - uv.y
	var lean: float = p.get("lean", 0.0)
	var wave: float = p.get("wave", 0.0)
	var x := (uv.x - 0.5) * size.x * float(p.get("sx", 1.0)) * f
	var y := -h * size.y * float(p.get("sy", 1.0))
	x += lean * pow(h, 1.6) * f
	if wave != 0.0:
		x += wave * sin(float(p.get("wave_t", 0.0)) + h * 2.6) * h * h
	var q := Vector2(x, y).rotated(float(p.get("tilt", 0.0)) * f)
	return feet + Vector2(p.get("offset", Vector2.ZERO)) + q


## A white copy of `t` that keeps its alpha, so a flash can be any colour.
static func silhouette(t: Texture2D) -> Texture2D:
	var key := t.get_rid()
	if _silhouettes.has(key):
		return _silhouettes[key]
	var img := t.get_image()
	if img == null:
		return t
	if img.is_compressed():
		img.decompress()
	img.clear_mipmaps()
	img.convert(Image.FORMAT_RGBA8)
	img.adjust_bcs(1000.0, 1.0, 0.0)  # any non-black pixel saturates to white; alpha untouched
	img.generate_mipmaps()
	var white := ImageTexture.create_from_image(img)
	_silhouettes[key] = white
	return white


## Drops the cached silhouettes (call when leaving the battle so nothing outlives it).
static func clear_cache() -> void:
	_silhouettes.clear()


static func _emit(ci: CanvasItem, t: Texture2D, pts: PackedVector2Array, uvs: PackedVector2Array, c: Color) -> void:
	var cols := PackedColorArray([c, c, c, c])
	for j in ROWS:
		for i in COLS:
			var a := j * (COLS + 1) + i
			var b := a + COLS + 1
			ci.draw_primitive(PackedVector2Array([pts[a], pts[a + 1], pts[b + 1], pts[b]]), cols,
				PackedVector2Array([uvs[a], uvs[a + 1], uvs[b + 1], uvs[b]]), t)
