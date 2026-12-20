extends SceneTree
## Generates the four demo pictures procedurally (original art, no external
## assets) into source_assets/, together with manifest.json.
##
##   godot --headless --path game --script res://tools/generate_images.gd

const OUT := "res://source_assets"

const RELEASES := [
	{"title": "Snowflake", "size": 256, "grid": 3},
	{"title": "Night Mountains", "size": 512, "grid": 3},
	{"title": "Pine Tree", "size": 768, "grid": 4},
	{"title": "Fireworks", "size": 1024, "grid": 4},
]

var _noise := FastNoiseLite.new()
var _rng := RandomNumberGenerator.new()


func _initialize() -> void:
	_rng.seed = 20261201
	_noise.seed = 1201
	_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	var dir := ProjectSettings.globalize_path(OUT)
	DirAccess.make_dir_recursive_absolute(dir)
	var manifest := []
	for i in RELEASES.size():
		var r: Dictionary = RELEASES[i]
		var img := Image.create_empty(r.size, r.size, false, Image.FORMAT_RGB8)
		match i:
			0: _snowflake(img)
			1: _mountains(img)
			2: _tree(img)
			3: _fireworks(img)
		var file := "day_%d.png" % (i + 1)
		img.save_png(dir.path_join(file))
		manifest.append({"title": r.title, "image": file, "grid": r.grid})
		print("wrote %s (%dx%d)" % [file, r.size, r.size])
	var f := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "  "))
	f.close()
	quit()


func _fill(img: Image, fn: Callable) -> void:
	var s := img.get_width()
	for y in s:
		for x in s:
			img.set_pixel(x, y, fn.call(float(x) / s, float(y) / s))


func _n(x: float, y: float, scale: float) -> float:
	return _noise.get_noise_2d(x * scale, y * scale) * 0.5 + 0.5


# Day 1: six-fold snowflake on a deep blue vignette.
func _snowflake(img: Image) -> void:
	_fill(img, func(u: float, v: float) -> Color:
		var p := Vector2(u - 0.5, v - 0.5)
		var r := p.length()
		var a := fposmod(atan2(p.y, p.x), PI / 3.0)
		a = min(a, PI / 3.0 - a)  # mirror inside each sector
		var q := Vector2(cos(a), sin(a)) * r
		var arm := absf(q.y) < 0.012 and r < 0.42
		var branch := false
		for b in [0.14, 0.24, 0.33]:
			var t: Vector2 = q - Vector2(b, 0)
			if t.x > 0 and t.x < 0.08 * (1.0 - b) and absf(t.y - t.x * 0.75) < 0.011:
				branch = true
		var hub := r < 0.05
		var bg := Color(0.05, 0.12, 0.32).lerp(Color(0.25, 0.45, 0.75), 1.0 - r * 1.6)
		bg = bg.lerp(Color(0.6, 0.75, 1.0), _n(u, v, 400) * 0.25)
		if arm or branch or hub:
			return Color(0.92, 0.97, 1.0).lerp(Color(0.6, 0.85, 1.0), r * 1.5)
		return bg)


# Day 2: layered mountains under a starry sky with a moon.
func _mountains(img: Image) -> void:
	var stars := {}
	for i in 220:
		stars[Vector2i(_rng.randi_range(0, 511), _rng.randi_range(0, 300))] = _rng.randf_range(0.5, 1.0)
	_fill(img, func(u: float, v: float) -> Color:
		var c := Color(0.08, 0.04, 0.2).lerp(Color(0.55, 0.3, 0.55), v * 1.2)
		var px := Vector2i(int(u * 512), int(v * 512))
		if stars.has(px):
			c = c.lerp(Color.WHITE, stars[px])
		if Vector2(u - 0.75, v - 0.2).length() < 0.07:
			c = Color(0.98, 0.95, 0.8)
		var layers := [
			[0.55, 0.45, 3.0, Color(0.36, 0.3, 0.55)],
			[0.72, 0.4, 5.0, Color(0.22, 0.2, 0.4)],
			[0.92, 0.35, 8.0, Color(0.12, 0.12, 0.24)],
		]
		for L in layers:
			var peak := pow(_n(u + L[2], L[2], 60.0 * L[2]), 1.6)
			var h: float = L[0] - L[1] * peak - 0.03 * _n(u, L[2] * 3.0, 1500.0)
			if v > h:
				c = (L[3] as Color).lerp(Color(0.5, 0.55, 0.8), 0.35 * _n(u, v, 300.0 + 100.0 * L[2]))
				if v < h + 0.03 * (1.0 + peak):
					c = Color(0.9, 0.92, 1.0)  # snow cap
		if v > 0.9 and _n(u, v, 2000.0) > 0.72:
			c = Color(0.85, 0.9, 1.0)  # snow on the ground
		return c)


# Day 3: a stylised pine tree with ornaments on a warm background.
func _tree(img: Image) -> void:
	var ornaments := []
	for i in 26:
		ornaments.append([Vector2(_rng.randf_range(0.3, 0.7), _rng.randf_range(0.25, 0.8)),
			[Color(0.9, 0.2, 0.2), Color(1.0, 0.8, 0.2), Color(0.3, 0.6, 1.0), Color(0.9, 0.4, 0.9)][i % 4]])
	_fill(img, func(u: float, v: float) -> Color:
		var c := Color(0.95, 0.7, 0.45).lerp(Color(0.6, 0.25, 0.3), v)
		if v > 0.88:
			c = Color(0.95, 0.96, 1.0).lerp(Color(0.8, 0.85, 0.95), _n(u, v, 60))
		var in_tree := false
		for tier in [[0.15, 0.42, 0.18], [0.3, 0.62, 0.26], [0.48, 0.85, 0.34]]:
			var top: float = tier[0]
			var bottom: float = tier[1]
			if v > top and v < bottom and absf(u - 0.5) < (v - top) / (bottom - top) * tier[2]:
				in_tree = true
		if in_tree:
			c = Color(0.1, 0.45, 0.2).lerp(Color(0.2, 0.65, 0.3), _n(u, v, 120))
			for o in ornaments:
				if Vector2(u, v).distance_to(o[0]) < 0.018:
					c = o[1]
		if v >= 0.85 and v < 0.92 and absf(u - 0.5) < 0.04:
			c = Color(0.4, 0.22, 0.1)
		var s := Vector2(u - 0.5, v - 0.13)
		var ang := atan2(s.y, s.x)
		if s.length() < 0.06 * (0.55 + 0.45 * absf(cos(ang * 2.5))):
			c = Color(1.0, 0.88, 0.2)
		return c)


# Day 4: fireworks over a city skyline.
func _fireworks(img: Image) -> void:
	var bursts := []
	for i in 7:
		bursts.append([Vector2(_rng.randf_range(0.12, 0.88), _rng.randf_range(0.12, 0.55)),
			_rng.randf_range(0.08, 0.17), Color.from_hsv(_rng.randf(), 0.75, 1.0), _rng.randi_range(14, 26)])
	var buildings := []
	var x := 0.0
	while x < 1.0:
		var w := _rng.randf_range(0.04, 0.1)
		buildings.append([x, x + w, _rng.randf_range(0.68, 0.85)])
		x += w
	_fill(img, func(u: float, v: float) -> Color:
		var c := Color(0.02, 0.02, 0.08).lerp(Color(0.12, 0.08, 0.25), v)
		for b in bursts:
			var d: Vector2 = Vector2(u, v) - b[0]
			var r := d.length()
			var rays: float = b[3]
			var ray := absf(fposmod(atan2(d.y, d.x) / TAU * rays, 1.0) - 0.5)
			if r < b[1] and ray > 0.38:
				c = c.lerp(b[2], clampf(1.2 - r / b[1], 0.0, 1.0))
			if r < 0.012:
				c = Color.WHITE
		for bd in buildings:
			if u >= bd[0] and u < bd[1] and v > bd[2]:
				c = Color(0.05, 0.05, 0.1)
				var wx := fposmod(u * 90.0, 1.0)
				var wy := fposmod(v * 70.0, 1.0)
				if wx > 0.3 and wx < 0.7 and wy > 0.3 and wy < 0.7 and _n(floor(u * 90), floor(v * 70), 1.7) > 0.55:
					c = Color(1.0, 0.85, 0.4)
		return c)
