class_name KeyState
extends RefCounted
## What a client remembers about the keys it has received, for either scheme.
##
## Chain:       latest release h and its key K_h (the anchor K_0 while h = 0).
##              Older keys are re-derived on demand.
## Independent: every received key K_1..K_h.
##
## Saved file layout: u32 h, then 32 bytes (chain) or 32*h bytes (independent).

var scheme: ReleaseBundle.Scheme
var latest_day := 0
var latest_key := PackedByteArray()          # chain only
var keys: Array[PackedByteArray] = []        # independent only
var _bundle: ReleaseBundle
var _derived_cache := {}                     # chain: day -> key, in memory only


func _init(bundle: ReleaseBundle) -> void:
	_bundle = bundle
	scheme = bundle.scheme
	if scheme == ReleaseBundle.Scheme.CHAIN:
		latest_key = bundle.anchor()


## Applies a key server response (u32 big-endian d, then key bytes).
## Returns {ok, day, unlocked: Array[int], hashes, usec, error}.
func apply_response(body: PackedByteArray, verify := true) -> Dictionary:
	var result := {"ok": false, "day": latest_day, "unlocked": [], "hashes": 0, "usec": 0, "error": ""}
	if body.size() < 4:
		result.error = "response too short"
		return result
	var day := (body[0] << 24) | (body[1] << 16) | (body[2] << 8) | body[3]
	var payload := body.slice(4)
	result.day = day
	if day > _bundle.releases:
		result.error = "server reported release %d of %d" % [day, _bundle.releases]
		return result
	if day <= latest_day:
		result.ok = true  # nothing new
		return result

	var t0 := Time.get_ticks_usec()
	var accepted: Dictionary
	if scheme == ReleaseBundle.Scheme.CHAIN:
		accepted = KeyChain.catch_up(payload, day, latest_key, latest_day)
		result.hashes = day - latest_day
	else:
		accepted = accept_independent(_bundle, payload, latest_day, day, verify)
		result.hashes = (day - latest_day) if verify else 0
	result.usec = Time.get_ticks_usec() - t0

	if not accepted.ok:
		result.error = "key rejected: does not match the bundle"
		return result
	var new_keys: Array[PackedByteArray] = accepted.keys
	for i in new_keys.size():
		var d := latest_day + 1 + i
		result.unlocked.append(d)
		if scheme == ReleaseBundle.Scheme.CHAIN:
			_derived_cache[d] = new_keys[i]
		else:
			keys.append(new_keys[i])
	if scheme == ReleaseBundle.Scheme.CHAIN:
		latest_key = new_keys[new_keys.size() - 1]
	latest_day = day
	result.day = day
	result.ok = true
	return result


## Baseline catch-up: splits the payload into keys K_{h+1}..K_d and, if asked,
## checks each one against SHA-256(K_i) shipped in the bundle.
static func accept_independent(bundle: ReleaseBundle, payload: PackedByteArray,
		have: int, day: int, verify: bool) -> Dictionary:
	var gap := day - have
	var out: Array[PackedByteArray] = []
	if payload.size() != gap * KeyChain.KEY_SIZE:
		return {"ok": false, "keys": out}
	out.resize(gap)
	for i in gap:
		var k := payload.slice(i * KeyChain.KEY_SIZE, (i + 1) * KeyChain.KEY_SIZE)
		if verify and not bundle.verify_independent_key(have + 1 + i, k):
			return {"ok": false, "keys": out}
		out[i] = k
	return {"ok": true, "keys": out}


func is_unlocked(day: int) -> bool:
	return day >= 1 and day <= latest_day


## Key of an unlocked release. For the chain this costs (h - day) hashes the
## first time; the result is kept in memory for the session.
func key_for(day: int) -> PackedByteArray:
	if not is_unlocked(day):
		return PackedByteArray()
	if scheme == ReleaseBundle.Scheme.INDEPENDENT:
		return keys[day - 1]
	if not _derived_cache.has(day):
		_derived_cache[day] = KeyChain.derive(latest_key, latest_day - day)
	return _derived_cache[day]


# --------------------------------------------------------------------------- #
# Persistence
# --------------------------------------------------------------------------- #

func to_bytes() -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(4)
	out.encode_u32(0, latest_day)
	if scheme == ReleaseBundle.Scheme.CHAIN:
		out.append_array(latest_key)
	else:
		for k in keys:
			out.append_array(k)
	return out


## Restores saved state; returns false (and keeps the fresh state) if the
## data is malformed or does not verify against the bundle.
func from_bytes(data: PackedByteArray) -> bool:
	if data.size() < 4:
		return false
	var day := data.decode_u32(0)
	var rest := data.slice(4)
	if day > _bundle.releases:
		return false
	if scheme == ReleaseBundle.Scheme.CHAIN:
		if rest.size() != KeyChain.KEY_SIZE:
			return false
		if KeyChain.derive(rest, day) != _bundle.anchor():
			return false
		latest_key = rest
	else:
		if rest.size() != day * KeyChain.KEY_SIZE:
			return false
		var accepted := accept_independent(_bundle, rest, 0, day, true)
		if not accepted.ok:
			return false
		keys = accepted.keys
	latest_day = day
	_derived_cache.clear()
	return true


func save(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_buffer(to_bytes())
	f.close()
	return OK


func load_file(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	return from_bytes(FileAccess.get_file_as_bytes(path))
