class_name KeyChain
extends RefCounted
## Reverse SHA-256 hash chain used as the key schedule.
##
## The developer picks a random seed K_N for the last release N and derives
## every earlier key with K_{d-1} = SHA-256(K_d). Keys are released in the
## order K_1, K_2, ..., K_N, so knowing K_d lets a client compute every key
## before it but, by preimage resistance, none after it.
## The public anchor K_0 = SHA-256(K_1) is shipped with the content and is
## used to verify released keys.

const KEY_SIZE := 32

static var _ctx := HashingContext.new()


static func hash_key(key: PackedByteArray) -> PackedByteArray:
	_ctx.start(HashingContext.HASH_SHA256)
	_ctx.update(key)
	return _ctx.finish()


## Applies SHA-256 [param steps] times: returns K_{d-steps} given K_d.
static func derive(key: PackedByteArray, steps: int) -> PackedByteArray:
	var k := key
	for i in steps:
		k = hash_key(k)
	return k


## Builds the whole chain from a seed. Returns [K_0, K_1, ..., K_N], where
## K_N = seed and K_0 is the public anchor.
static func build(seed: PackedByteArray, releases: int) -> Array[PackedByteArray]:
	var keys: Array[PackedByteArray] = []
	keys.resize(releases + 1)
	keys[releases] = seed
	for d in range(releases, 0, -1):
		keys[d - 1] = hash_key(keys[d])
	return keys


## Catch-up step on the client. Given the newly released key K_new for day
## [param new_day] and a trusted key K_old for [param old_day] (the anchor K_0
## when old_day is 0), derives K_{new_day-1} ... K_{old_day} and checks that
## the chain reaches K_old. Costs exactly (new_day - old_day) hashes.
## Returns {ok, keys} where keys[i] is K_{old_day+1+i}, i.e. the keys of the
## releases that were just unlocked, oldest first.
static func catch_up(new_key: PackedByteArray, new_day: int,
		old_key: PackedByteArray, old_day: int) -> Dictionary:
	var gap := new_day - old_day
	var keys: Array[PackedByteArray] = []
	if gap <= 0 or new_key.size() != KEY_SIZE:
		return {"ok": false, "keys": keys}
	keys.resize(gap)
	var k := new_key
	for i in range(gap - 1, -1, -1):
		keys[i] = k
		k = hash_key(k)
	return {"ok": k == old_key, "keys": keys}
