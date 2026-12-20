class_name KeyClient
extends Node
## Asks the key server for new keys. Add it to the scene tree, then await
## fetch(). The server URL and calendar name are set by the caller.

var base_url := "http://127.0.0.1:8080"
var calendar := ""
## Unix time to simulate on the server (requires --allow-time-override).
## Negative means "use the server's real clock".
var simulated_time := -1.0

## Seconds before a request gives up; 0 disables the timeout.
var timeout := 10.0


## Sends one GET request on its own HTTPRequest node, so overlapping calls
## never collide. Returns [result, status, headers, body].
func _send(url: String) -> Array:
	var http := HTTPRequest.new()
	http.use_threads = false
	http.timeout = timeout
	add_child(http)
	var err := http.request(url)
	if err != OK:
		http.queue_free()
		return [HTTPRequest.RESULT_REQUEST_FAILED, 0, PackedStringArray(), PackedByteArray()]
	var res: Array = await http.request_completed
	http.queue_free()
	return res


## Returns {ok, body, body_bytes, http_bytes, status, error}.
## http_bytes is the full response size: status line, headers and body.
func fetch(have: int) -> Dictionary:
	var url := "%s/calendars/%s/keys?have=%d" % [base_url, calendar.uri_encode(), have]
	if simulated_time >= 0.0:
		url += "&at=%d" % int(simulated_time)
	var res: Array = await _send(url)
	var result: int = res[0]
	var status: int = res[1]
	var headers: PackedStringArray = res[2]
	var body: PackedByteArray = res[3]
	if result != HTTPRequest.RESULT_SUCCESS:
		return {"ok": false, "error": "cannot reach key server (result %d)" % result}
	if status != 200:
		return {"ok": false, "status": status, "error": "server answered %d: %s" % [status, body.get_string_from_utf8()]}
	return {
		"ok": true, "status": status, "body": body,
		"body_bytes": body.size(), "http_bytes": response_size(status, headers, body),
	}


## Calendar metadata: {ok, scheme, releases, start_time, period, now, current}.
func fetch_meta() -> Dictionary:
	var res: Array = await _send("%s/calendars/%s" % [base_url, calendar.uri_encode()])
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		return {"ok": false, "error": "cannot reach key server"}
	var meta = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())
	if not (meta is Dictionary):
		return {"ok": false, "error": "bad metadata"}
	meta.ok = true
	return meta


## Reconstructs the on-the-wire size of an HTTP/1.1 response.
static func response_size(status: int, headers: PackedStringArray, body: PackedByteArray) -> int:
	var size := ("HTTP/1.1 %d %s\r\n" % [status, "OK" if status == 200 else ""]).length()
	for h in headers:
		size += h.length() + 2
	return size + 2 + body.size()
