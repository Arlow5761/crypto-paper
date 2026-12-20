extends SceneTree
## Client-side measurements for the paper. Run headless:
##
##   godot --headless --path game --script res://bench/bench_client.gd -- \
##       --out /abs/path/results [--server http://127.0.0.1:8090] [--reps 100]
##       [--stages derivation,aes,storage,bundle,transit]
##
## The transit stage needs a key server started with --allow-time-override
## and calendars named bench-<scheme>-<N> starting at t = 0 with a one day
## period (tools/run_benchmarks.sh sets this up).

const NS := [4, 25, 100, 365, 1000]
const N_MAX := 1000
const WARMUP := 10
const AES_SIZES := [1024, 64 * 1024, 1024 * 1024, 16 * 1024 * 1024]
const DAY := 86400

var out_dir := ""
var server := "http://127.0.0.1:8090"
var reps := 100
var stages := ["derivation", "aes", "storage", "bundle", "transit"]
var crypto := Crypto.new()


func _initialize() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	out_dir = args.get("out", "")
	if out_dir.is_empty():
		printerr("missing --out")
		quit(1)
		return
	server = args.get("server", server)
	reps = int(args.get("reps", reps))
	if args.has("stages"):
		stages = Array(args.stages.split(","))
	DirAccess.make_dir_recursive_absolute(out_dir)
	_run()


func _run() -> void:
	_write_env()
	if "derivation" in stages: _bench_derivation()
	if "aes" in stages: _bench_aes()
	if "storage" in stages: _bench_client_storage()
	if "bundle" in stages: _bench_bundle()
	if "transit" in stages: await _bench_transit()
	print("done")
	quit()


# --------------------------------------------------------------------------- #
# Key derivation overhead when catching up on a gap of k releases.
# Starting state h = 0 (anchor / no keys), new release d = k.
# --------------------------------------------------------------------------- #

func _bench_derivation() -> void:
	var chain := KeyChain.build(crypto.generate_random_bytes(32), N_MAX)  # [K_0..K_N]
	var indep: Array[PackedByteArray] = []
	var bundle := ReleaseBundle.new()
	bundle.scheme = ReleaseBundle.Scheme.INDEPENDENT
	bundle.releases = N_MAX
	var payload_all := PackedByteArray()
	for i in N_MAX:
		var k := crypto.generate_random_bytes(32)
		indep.append(k)
		bundle.check_values.append(KeyChain.hash_key(k))
		payload_all.append_array(k)

	var rows := []
	for k in range(1, N_MAX + 1):
		var payload := payload_all.slice(0, k * 32)
		var chain_us := _time(func(): return KeyChain.catch_up(chain[k], k, chain[0], 0).ok)
		var verify_us := _time(func(): return KeyState.accept_independent(bundle, payload, 0, k, true).ok)
		var plain_us := _time(func(): return KeyState.accept_independent(bundle, payload, 0, k, false).ok)
		rows.append({
			"k": k,
			"chain_median_us": _median(chain_us), "chain_p95_us": _p95(chain_us),
			"indep_verify_median_us": _median(verify_us), "indep_verify_p95_us": _p95(verify_us),
			"indep_noverify_median_us": _median(plain_us), "indep_noverify_p95_us": _p95(plain_us),
		})
		if k % 100 == 0:
			print("derivation k=%d chain=%.1fus" % [k, _median(chain_us)])
	_write_csv("client_derivation.csv", rows)

	# Raw cost of one SHA-256 over a 32 byte key.
	var hash_samples := []
	var key := chain[N_MAX]
	for r in reps:
		var t0 := Time.get_ticks_usec()
		for i in 10000:
			key = KeyChain.hash_key(key)
		hash_samples.append(float(Time.get_ticks_usec() - t0) / 10000.0)
	_write_csv("client_hash.csv", [{"median_us": _median(hash_samples), "p95_us": _p95(hash_samples)}])


## Runs fn WARMUP + reps times and returns the timed samples in microseconds.
func _time(fn: Callable) -> Array:
	for i in WARMUP:
		fn.call()
	var samples := []
	samples.resize(reps)
	for i in reps:
		var t0 := Time.get_ticks_usec()
		var ok: bool = fn.call()
		samples[i] = Time.get_ticks_usec() - t0
		if not ok:
			push_error("benchmark call failed")
	return samples


# --------------------------------------------------------------------------- #
# AES-256-CBC decryption of a release of a given size, for comparison.
# --------------------------------------------------------------------------- #

func _bench_aes() -> void:
	var rows := []
	var key := crypto.generate_random_bytes(32)
	for size in AES_SIZES:
		var plain := crypto.generate_random_bytes(size)
		var record := ReleaseBundle.encrypt_record(key, plain)
		var iv := record.slice(4, 20)
		var data := record.slice(20)
		var n := reps if size < 4 * 1024 * 1024 else maxi(10, reps / 5)
		var samples := []
		for i in WARMUP + n:
			var t0 := Time.get_ticks_usec()
			var aes := AESContext.new()
			aes.start(AESContext.MODE_CBC_DECRYPT, key, iv)
			var out := aes.update(data)
			aes.finish()
			var dt := Time.get_ticks_usec() - t0
			if i >= WARMUP:
				samples.append(dt)
			elif i == 0 and ReleaseBundle.unpad(out) != plain:
				push_error("AES round trip failed")
		rows.append({"bytes": size, "median_us": _median(samples), "p95_us": _p95(samples), "reps": n})
		print("aes %d bytes: %.1fus" % [size, _median(samples)])
	_write_csv("client_aes.csv", rows)


# --------------------------------------------------------------------------- #
# Key state stored on the client after catching up to release d.
# --------------------------------------------------------------------------- #

func _bench_client_storage() -> void:
	var rows := []
	var seed := crypto.generate_random_bytes(32)
	var chain := KeyChain.build(seed, N_MAX)
	var chain_bundle := ReleaseBundle.new()
	chain_bundle.scheme = ReleaseBundle.Scheme.CHAIN
	chain_bundle.releases = N_MAX
	chain_bundle.check_values.append(chain[0])
	var ind_bundle := ReleaseBundle.new()
	ind_bundle.scheme = ReleaseBundle.Scheme.INDEPENDENT
	ind_bundle.releases = N_MAX
	var ind_keys := PackedByteArray()
	for i in N_MAX:
		var k := crypto.generate_random_bytes(32)
		ind_keys.append_array(k)
		ind_bundle.check_values.append(KeyChain.hash_key(k))

	var cs := KeyState.new(chain_bundle)
	var ist := KeyState.new(ind_bundle)
	var path_c := "user://bench_chain.bin"
	var path_i := "user://bench_indep.bin"
	for d in range(1, N_MAX + 1):
		var rc := cs.apply_response(_response(d, chain[d]))
		var ri := ist.apply_response(_response(d, ind_keys.slice((d - 1) * 32, d * 32)))
		if not (rc.ok and ri.ok):
			push_error("storage benchmark: key rejected at d=%d" % d)
		cs.save(path_c)
		ist.save(path_i)
		rows.append({
			"d": d,
			"chain_bytes": FileAccess.get_file_as_bytes(path_c).size(),
			"indep_bytes": FileAccess.get_file_as_bytes(path_i).size(),
		})
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path_c))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path_i))
	_write_csv("client_storage.csv", rows)


func _response(day: int, keys: PackedByteArray) -> PackedByteArray:
	var b := PackedByteArray([(day >> 24) & 0xff, (day >> 16) & 0xff, (day >> 8) & 0xff, day & 0xff])
	b.append_array(keys)
	return b


# --------------------------------------------------------------------------- #
# Verification data and fixed overhead shipped in the bundle.
# --------------------------------------------------------------------------- #

func _bench_bundle() -> void:
	var rows := []
	for n in NS:
		var keys: Array[PackedByteArray] = []
		var plain: Array[PackedByteArray] = []
		for i in n:
			keys.append(crypto.generate_random_bytes(32))
			plain.append(PackedByteArray())
		for scheme in [ReleaseBundle.Scheme.CHAIN, ReleaseBundle.Scheme.INDEPENDENT]:
			var bytes := ReleaseBundle.build(scheme, keys, plain)
			var parsed := ReleaseBundle.parse(bytes)
			rows.append({
				"n": n, "scheme": "chain" if scheme == ReleaseBundle.Scheme.CHAIN else "independent",
				"check_bytes": parsed.check_values.size() * KeyChain.KEY_SIZE,
				"empty_bundle_bytes": bytes.size(),
			})
	_write_csv("bundle_overhead.csv", rows)


# --------------------------------------------------------------------------- #
# Bytes on the wire for a catch-up of k releases (h = 0, d = k).
# --------------------------------------------------------------------------- #

func _bench_transit() -> void:
	var client := KeyClient.new()
	client.base_url = server
	root.add_child(client)
	# The earlier stages block the main loop for a long time; the first frame
	# after them has a huge delta that would trip HTTPRequest's timeout timer.
	await process_frame
	await process_frame
	client._http.timeout = 0.0
	var rows := []
	for n in NS:
		for scheme in ["chain", "independent"]:
			client.calendar = "bench-%s-%d" % [scheme, n]
			for k in range(1, n + 1):
				client.simulated_time = (k - 1) * DAY + 1
				var res: Dictionary = await client.fetch(0)
				if not res.ok:
					printerr("transit request failed: %s" % res.error)
					quit(1)
					return
				var day: int = (res.body[0] << 24) | (res.body[1] << 16) | (res.body[2] << 8) | res.body[3]
				if day != k:
					push_error("transit: expected day %d, got %d" % [k, day])
				rows.append({"n": n, "scheme": scheme, "k": k,
					"body_bytes": res.body_bytes, "http_bytes": res.http_bytes})
		print("transit n=%d done" % n)
	_write_csv("transit.csv", rows)
	client.queue_free()


# --------------------------------------------------------------------------- #
# Helpers
# --------------------------------------------------------------------------- #

func _median(samples: Array) -> float:
	var s := samples.duplicate()
	s.sort()
	var m := s.size() / 2
	return float(s[m]) if s.size() % 2 == 1 else (s[m - 1] + s[m]) / 2.0


func _p95(samples: Array) -> float:
	var s := samples.duplicate()
	s.sort()
	return float(s[int(0.95 * (s.size() - 1))])


func _write_csv(file: String, rows: Array) -> void:
	var f := FileAccess.open(out_dir.path_join(file), FileAccess.WRITE)
	var cols: Array = rows[0].keys()
	f.store_line(",".join(cols))
	for r in rows:
		f.store_line(",".join(cols.map(func(c): return str(r[c]))))
	f.close()
	print("wrote %s (%d rows)" % [file, rows.size()])


func _write_env() -> void:
	var f := FileAccess.open(out_dir.path_join("client_env.txt"), FileAccess.WRITE)
	f.store_line("godot %s" % Engine.get_version_info().string)
	f.store_line("%s %s" % [OS.get_name(), OS.get_version()])
	f.store_line(OS.get_processor_name())
	f.store_line("cores %d" % OS.get_processor_count())
	f.store_line("reps %d warmup %d" % [reps, WARMUP])
	f.close()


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
