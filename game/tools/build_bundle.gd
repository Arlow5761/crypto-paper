extends SceneTree
## Developer-side build tool: encrypts every release into one bundle.
##
##   godot --headless --path game --script res://tools/build_bundle.gd -- \
##       --keys path/to/exported.keys --scheme chain|independent \
##       [--assets res://source_assets] --out res://content/demo_chain.hcb
##
## The keys file holds K_1..K_N (32 bytes each), as written by
## `keyserver.py export`. Each release's plaintext is var_to_bytes() of
## {day, title, grid, image} where image holds the PNG file's bytes.

func _initialize() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	for required in ["keys", "scheme", "out"]:
		if not args.has(required):
			printerr("missing --%s" % required)
			quit(1)
			return
	var scheme := ReleaseBundle.Scheme.CHAIN if args.scheme == "chain" else ReleaseBundle.Scheme.INDEPENDENT
	var assets: String = ProjectSettings.globalize_path(args.get("assets", "res://source_assets"))

	var raw := FileAccess.get_file_as_bytes(args.keys)
	if raw.is_empty() or raw.size() % KeyChain.KEY_SIZE != 0:
		printerr("cannot read keys from %s" % args.keys)
		quit(1)
		return
	var keys: Array[PackedByteArray] = []
	for i in raw.size() / KeyChain.KEY_SIZE:
		keys.append(raw.slice(i * KeyChain.KEY_SIZE, (i + 1) * KeyChain.KEY_SIZE))

	var manifest: Array = JSON.parse_string(FileAccess.get_file_as_string(assets.path_join("manifest.json")))
	if manifest == null or manifest.size() != keys.size():
		printerr("manifest has %s releases but %d keys were given" % [manifest.size() if manifest else "no", keys.size()])
		quit(1)
		return

	var plaintexts: Array[PackedByteArray] = []
	for i in manifest.size():
		var entry: Dictionary = manifest[i]
		var content := {
			"day": i + 1,
			"title": entry.title,
			"grid": int(entry.grid),
			"image": FileAccess.get_file_as_bytes(assets.path_join(entry.image)),
		}
		plaintexts.append(var_to_bytes(content))

	var bundle := ReleaseBundle.build(scheme, keys, plaintexts)
	var out := ProjectSettings.globalize_path(args.out)
	DirAccess.make_dir_recursive_absolute(out.get_base_dir())
	var f := FileAccess.open(out, FileAccess.WRITE)
	f.store_buffer(bundle)
	f.close()

	# Sanity check: every release decrypts with its own key.
	var parsed := ReleaseBundle.parse(bundle)
	for d in range(1, keys.size() + 1):
		var c = parsed.decrypt(d, keys[d - 1])
		if not (c is Dictionary) or c.day != d:
			printerr("release %d does not decrypt" % d)
			quit(1)
			return
	print("wrote %s: %s, %d releases, %d bytes" % [out, args.scheme, keys.size(), bundle.size()])
	quit()


func _parse_args(argv: PackedStringArray) -> Dictionary:
	var out := {}
	var i := 0
	while i < argv.size():
		if argv[i].begins_with("--") and i + 1 < argv.size():
			out[argv[i].substr(2)] = argv[i + 1]
			i += 2
		else:
			i += 1
	return out
