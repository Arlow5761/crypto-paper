class_name ReleaseBundle
extends RefCounted
## The content file that is distributed to every player on day 0.
##
## Layout (all integers little-endian):
##   magic      "HCB1"                       4 bytes
##   scheme     0 = chain, 1 = independent   1 byte
##   releases   N                            4 bytes
##   check      chain:       anchor K_0                     32 bytes
##              independent: SHA-256(K_d) for d = 1..N   32*N bytes
##   N records, one per release d = 1..N:
##     length   ciphertext length L          4 bytes
##     iv       AES-CBC initialization vector 16 bytes
##     data     AES-256-CBC(K_d, PKCS#7(var_to_bytes(content)))  L bytes
##
## [code]content[/code] is a Dictionary with the release's assets.

enum Scheme { CHAIN = 0, INDEPENDENT = 1 }

const MAGIC := "HCB1"
const IV_SIZE := 16
const BLOCK := 16

var scheme: Scheme
var releases: int
## Chain: [K_0]. Independent: [H(K_1), ..., H(K_N)].
var check_values: Array[PackedByteArray] = []
var _records: Array[Dictionary] = []  # {iv, data}


static func load_file(path: String) -> ReleaseBundle:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		push_error("cannot read bundle %s" % path)
		return null
	return parse(bytes)


static func parse(bytes: PackedByteArray) -> ReleaseBundle:
	if bytes.size() < 9 or bytes.slice(0, 4).get_string_from_ascii() != MAGIC:
		push_error("not a release bundle")
		return null
	var b := ReleaseBundle.new()
	b.scheme = bytes[4] as Scheme
	b.releases = bytes.decode_u32(5)
	var pos := 9
	var checks := 1 if b.scheme == Scheme.CHAIN else b.releases
	for i in checks:
		b.check_values.append(bytes.slice(pos, pos + KeyChain.KEY_SIZE))
		pos += KeyChain.KEY_SIZE
	for d in b.releases:
		var length := bytes.decode_u32(pos)
		var iv := bytes.slice(pos + 4, pos + 4 + IV_SIZE)
		pos += 4 + IV_SIZE
		b._records.append({"iv": iv, "data": bytes.slice(pos, pos + length)})
		pos += length
	if pos != bytes.size():
		push_error("bundle has trailing or missing bytes")
		return null
	return b


## Anchor K_0 for chain bundles.
func anchor() -> PackedByteArray:
	return check_values[0]


## Checks a key for release [param day] against the shipped check value.
## Only meaningful for independent bundles (chain keys verify via catch_up).
func verify_independent_key(day: int, key: PackedByteArray) -> bool:
	return KeyChain.hash_key(key) == check_values[day - 1]


func encrypted_size(day: int) -> int:
	return _records[day - 1]["data"].size()


## Raw AES-256-CBC decryption of release [param day]; returns the padded-off
## plaintext bytes, or an empty array if the key is wrong.
func decrypt_bytes(day: int, key: PackedByteArray) -> PackedByteArray:
	var rec: Dictionary = _records[day - 1]
	var aes := AESContext.new()
	aes.start(AESContext.MODE_CBC_DECRYPT, key, rec["iv"])
	var padded := aes.update(rec["data"])
	aes.finish()
	return unpad(padded)


func decrypt(day: int, key: PackedByteArray) -> Variant:
	var plain := decrypt_bytes(day, key)
	if plain.is_empty():
		return null
	return bytes_to_var(plain)  # objects are not allowed, so this is safe


# --------------------------------------------------------------------------- #
# Writing (used by the build tool)
# --------------------------------------------------------------------------- #

static func pad(data: PackedByteArray) -> PackedByteArray:
	var n := BLOCK - data.size() % BLOCK
	var out := data.duplicate()
	for i in n:
		out.append(n)
	return out


static func unpad(data: PackedByteArray) -> PackedByteArray:
	if data.is_empty() or data.size() % BLOCK != 0:
		return PackedByteArray()
	var n := data[data.size() - 1]
	if n < 1 or n > BLOCK:
		return PackedByteArray()
	for i in n:
		if data[data.size() - 1 - i] != n:
			return PackedByteArray()
	return data.slice(0, data.size() - n)


static func encrypt_record(key: PackedByteArray, plaintext: PackedByteArray) -> PackedByteArray:
	var iv := Crypto.new().generate_random_bytes(IV_SIZE)
	var aes := AESContext.new()
	aes.start(AESContext.MODE_CBC_ENCRYPT, key, iv)
	var data := aes.update(pad(plaintext))
	aes.finish()
	var out := PackedByteArray()
	out.resize(4)
	out.encode_u32(0, data.size())
	out.append_array(iv)
	out.append_array(data)
	return out


## Serializes a bundle. [param keys] is [K_1..K_N]; [param plaintexts] holds
## the serialized content of each release.
static func build(p_scheme: Scheme, keys: Array[PackedByteArray],
		plaintexts: Array[PackedByteArray]) -> PackedByteArray:
	assert(keys.size() == plaintexts.size())
	var out := MAGIC.to_ascii_buffer()
	out.append(p_scheme)
	var n := PackedByteArray()
	n.resize(4)
	n.encode_u32(0, keys.size())
	out.append_array(n)
	if p_scheme == Scheme.CHAIN:
		out.append_array(KeyChain.hash_key(keys[0]))  # K_0 = H(K_1)
	else:
		for k in keys:
			out.append_array(KeyChain.hash_key(k))
	for d in keys.size():
		out.append_array(encrypt_record(keys[d], plaintexts[d]))
	return out
