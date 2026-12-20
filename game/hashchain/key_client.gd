class_name KeyClient
extends Node
## Asks the key server for new keys. Add it to the scene tree, then await
## fetch(). The server URL and calendar name are set by the caller.

var base_url := "http://127.0.0.1:8080"
var calendar := ""
## Unix time to simulate on the server (requires --allow-time-override).
## Negative means "use the server's real clock".
var simulated_time := -1.0

var _http: HTTPRequest


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.use_threads = false
	_http.timeout = 10.0
	add_child(_http)


## Returns {ok, body, body_bytes, http_bytes, status, error}.
## http_bytes is the full response size: status line, headers and body.
func fetch(have: int) -> Dictionary:
	var url := "%s/calendars/%s/keys?have=%d" % [base_url, calendar.uri_encode(), have]
	if simulated_time >= 0.0:
		url += "&at=%d" % int(simulated_time)
	var err := _http.request(url)
	if err != OK:
		return {"ok": false, "error": "request failed (%s)" % error_string(err)}
	var res: Array = await _http.request_completed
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
	var err := _http.request("%s/calendars/%s" % [base_url, calendar.uri_encode()])
	if err != OK:
		return {"ok": false, "error": "request failed (%s)" % error_string(err)}
	var res: Array = await _http.request_completed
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
