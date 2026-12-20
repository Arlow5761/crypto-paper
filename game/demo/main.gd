extends Control
## Advent puzzle calendar demo.
##
## All four pictures ship encrypted in res://content/demo_<scheme>.hcb.
## "Sync" asks the key server for the newest key; doors unlock once their key
## arrives. The debug controls simulate later dates on the server (it must run
## with --allow-time-override) and corrupt a response to show it is rejected.

const SERVER := "http://127.0.0.1:8080"
const SCHEMES := ["chain", "independent"]

var scheme := "chain"
var bundle: ReleaseBundle
var state: KeyState
var client: KeyClient
var meta := {}
var sim_day := -1            # simulated release on the server; -1 = real clock
var tamper_next := false
var _textures := {}          # day -> ImageTexture

var _doors: Array[Button] = []
var _stats: RichTextLabel
var _log: RichTextLabel
var _day_label: Label
var _overlay: Control
var _puzzle: SlidingPuzzle
var _puzzle_title: Label
var _puzzle_info: Label
var _tamper_box: CheckBox


func _ready() -> void:
	client = KeyClient.new()
	client.base_url = SERVER
	add_child(client)
	_build_ui()
	await _load_scheme(scheme)


# --------------------------------------------------------------------------- #
# Key handling
# --------------------------------------------------------------------------- #

func _save_path() -> String:
	return "user://keys_%s.bin" % scheme


func _load_scheme(s: String) -> void:
	while _busy:
		await get_tree().process_frame
	_busy = true
	await _do_load_scheme(s)
	_busy = false


func _do_load_scheme(s: String) -> void:
	scheme = s
	_textures.clear()
	bundle = ReleaseBundle.load_file("res://content/demo_%s.hcb" % scheme)
	if bundle == null:
		_print("[color=red]Missing content bundle. Run tools/setup_demo.sh first.[/color]")
		return
	state = KeyState.new(bundle)
	if state.load_file(_save_path()):
		_print("Loaded saved keys: releases 1-%d unlocked from %d stored bytes." % [state.latest_day, state.to_bytes().size()])
	client.calendar = "demo-" + scheme
	meta = await client.fetch_meta()
	if not meta.get("ok", false):
		_print("[color=red]%s at %s[/color]" % [meta.get("error", "error"), SERVER])
	elif sim_day < 0:
		sim_day = int(meta.current)
	_refresh()


var _busy := false

func _sync() -> void:
	if state == null or _busy:
		return
	_busy = true
	await _do_sync()
	_busy = false


func _do_sync() -> void:
	if meta.get("ok", false):
		client.simulated_time = meta.start_time + (sim_day - 1) * meta.period + 1 if sim_day >= 1 else meta.start_time - 1
	var have := state.latest_day
	var res: Dictionary = await client.fetch(have)
	if not res.ok:
		_print("[color=red]%s[/color]" % res.error)
		return
	var body: PackedByteArray = res.body
	if tamper_next and body.size() > 4:
		body[body.size() - 1] ^= 0x01
		tamper_next = false
		_tamper_box.button_pressed = false
		_print("[color=orange]Debug: flipped one bit of the received key.[/color]")
	var r := state.apply_response(body)
	_stats.text = _stats_text(res, r, have)
	if not r.ok:
		_print("[color=red]%s[/color]" % r.error)
	elif r.unlocked.is_empty():
		_print("Up to date (release %d). Received %d bytes." % [state.latest_day, res.body_bytes])
	else:
		state.save(_save_path())
		_print("Unlocked release(s) %s: %d byte response, %d hash(es) in %d us." % [
			", ".join(r.unlocked.map(func(d): return str(d))), res.body_bytes, r.hashes, r.usec])
	_refresh()


func _stats_text(res: Dictionary, r: Dictionary, have: int) -> String:
	var gap: int = maxi(0, r.day - have) if r.ok else 0
	return "\n".join([
		"[b]Scheme:[/b] %s" % ("reverse hash chain" if scheme == "chain" else "independent keys"),
		"[b]Server release:[/b] %d of %d" % [r.day, bundle.releases],
		"[b]Catch-up gap:[/b] %d" % gap,
		"[b]Response body:[/b] %d B (HTTP total %d B)" % [res.body_bytes, res.http_bytes],
		"[b]Hashes computed:[/b] %d" % r.hashes,
		"[b]Catch-up time:[/b] %d us" % r.usec,
		"[b]Stored key state:[/b] %d B" % state.to_bytes().size(),
		"[b]Bundle check data:[/b] %d B" % (bundle.check_values.size() * KeyChain.KEY_SIZE),
	])


func _open_day(day: int) -> void:
	if not state.is_unlocked(day):
		_print("Release %d is still locked." % day)
		return
	var tex := _texture_for(day)
	if tex == null:
		return
	var content: Dictionary = _content_cache[day]
	_puzzle_title.text = "Day %d: %s" % [day, content.title]
	_puzzle.setup(tex, content.grid)
	_puzzle_info.text = "%dx%d puzzle, %d KiB encrypted. Click tiles next to the gap." % [
		content.grid, content.grid, bundle.encrypted_size(day) / 1024]
	_overlay.show()


var _content_cache := {}

func _texture_for(day: int) -> ImageTexture:
	if _textures.has(day):
		return _textures[day]
	var t0 := Time.get_ticks_usec()
	var key := state.key_for(day)
	var t1 := Time.get_ticks_usec()
	var content = bundle.decrypt(day, key)
	var t2 := Time.get_ticks_usec()
	if not (content is Dictionary):
		_print("[color=red]Release %d failed to decrypt.[/color]" % day)
		return null
	var img := Image.new()
	img.load_png_from_buffer(content.image)
	_textures[day] = ImageTexture.create_from_image(img)
	_content_cache[day] = content
	_print("Opened release %d: key in %d us, decryption in %d us." % [day, t1 - t0, t2 - t1])
	return _textures[day]


# --------------------------------------------------------------------------- #
# UI
# --------------------------------------------------------------------------- #

func _refresh() -> void:
	_day_label.text = "Server day: %s" % (str(sim_day) if sim_day >= 0 else "?")
	for i in _doors.size():
		var day := i + 1
		var door := _doors[i]
		if state != null and state.is_unlocked(day):
			door.icon = _texture_for(day)
			door.text = ""
			door.tooltip_text = "Day %d" % day
			door.modulate = Color.WHITE
		else:
			door.icon = null
			door.text = "Day %d\nlocked" % day
			door.modulate = Color(0.7, 0.7, 0.75)


func _print(msg: String) -> void:
	_log.append_text(msg + "\n")


func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color(0.1, 0.11, 0.16)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	add_child(margin)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 12)
	margin.add_child(root)

	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 10)
	root.add_child(bar)
	var title := Label.new()
	title.text = "Advent Puzzle Calendar"
	title.add_theme_font_size_override("font_size", 24)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(title)
	_day_label = Label.new()
	bar.add_child(_day_label)
	var picker := OptionButton.new()
	picker.name = "SchemePicker"
	picker.add_item("Hash chain")
	picker.add_item("Independent keys")
	picker.item_selected.connect(func(i: int) -> void:
		await _load_scheme(SCHEMES[i]))
	bar.add_child(picker)
	bar.add_child(_button("Sync", "SyncButton", _sync))
	bar.add_child(_button("Next day (debug)", "NextDayButton", func():
		if meta.get("ok", false):
			sim_day = mini(sim_day + 1, int(meta.releases))
		_refresh()))
	_tamper_box = CheckBox.new()
	_tamper_box.name = "TamperBox"
	_tamper_box.text = "Tamper next key"
	_tamper_box.toggled.connect(func(on): tamper_next = on)
	bar.add_child(_tamper_box)
	bar.add_child(_button("Forget keys", "ForgetButton", func():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_save_path()))
		_print("Deleted stored keys for %s." % scheme)
		await _load_scheme(scheme)))

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 16)
	root.add_child(body)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 12)
	body.add_child(grid)
	for i in 4:
		var door := Button.new()
		door.name = "Door%d" % (i + 1)
		door.custom_minimum_size = Vector2(200, 200)
		door.expand_icon = true
		door.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		door.add_theme_font_size_override("font_size", 22)
		door.pressed.connect(_open_day.bind(i + 1))
		grid.add_child(door)
		_doors.append(door)

	var side := VBoxContainer.new()
	side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(side)
	_stats = RichTextLabel.new()
	_stats.bbcode_enabled = true
	_stats.fit_content = true
	_stats.text = "Press Sync to ask the key server for keys."
	side.add_child(_stats)
	side.add_child(HSeparator.new())
	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.scroll_following = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	side.add_child(_log)

	_overlay = PanelContainer.new()
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_overlay.hide()
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = Color(0.1, 0.11, 0.16)
	panel_style.set_content_margin_all(16)
	_overlay.add_theme_stylebox_override("panel", panel_style)
	add_child(_overlay)
	var ov := VBoxContainer.new()
	_overlay.add_child(ov)
	var head := HBoxContainer.new()
	ov.add_child(head)
	_puzzle_title = Label.new()
	_puzzle_title.add_theme_font_size_override("font_size", 22)
	_puzzle_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_puzzle_title)
	head.add_child(_button("Back", "BackButton", func(): _overlay.hide()))
	_puzzle = SlidingPuzzle.new()
	_puzzle.name = "Puzzle"
	_puzzle.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_puzzle.solved.connect(func(): _puzzle_info.text = "Solved in %d moves!" % _puzzle.moves)
	ov.add_child(_puzzle)
	_puzzle_info = Label.new()
	_puzzle_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	ov.add_child(_puzzle_info)


func _button(text: String, node_name: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.name = node_name
	b.pressed.connect(cb)
	return b
