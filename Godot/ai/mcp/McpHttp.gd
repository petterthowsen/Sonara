# McpHttp.gd
# The small slice of HTTP/1.1 the MCP server speaks (spec 063, REQ-003/REQ-014): parse one
# request from the bytes read so far, write one response, and check Host / Origin values
# against the loopback names. Pure functions; nothing here touches a socket.
class_name McpHttp extends RefCounted


## Request head (request line plus headers, blank line included) larger than this: 431.
const MAX_HEADER_BYTES := 16 * 1024
## Request body larger than this: 413.
const MAX_BODY_BYTES := 4 * 1024 * 1024
## Host names accepted in `Host` and `Origin` (lower case, IPv6 in brackets).
const LOCAL_HOSTS: PackedStringArray = ["localhost", "127.0.0.1", "[::1]"]

const REASONS := {
	200: "OK",
	202: "Accepted",
	400: "Bad Request",
	403: "Forbidden",
	404: "Not Found",
	405: "Method Not Allowed",
	408: "Request Timeout",
	411: "Length Required",
	413: "Content Too Large",
	417: "Expectation Failed",
	431: "Request Header Fields Too Large",
	500: "Internal Server Error",
	503: "Service Unavailable",
}


## Parse one request from `buffer` (everything read from the connection so far).
## Returns a Dictionary with `state`:
## - `"incomplete"`: read more. Once the head is complete it also carries `method`, `path`,
##   `target`, `headers` and `head_complete: true`, so Host / Origin can be checked before the
##   body arrives.
## - `"ok"`: `method`, `path` (target without the query), `target`, `headers` (lower-cased
##   names; repeated headers joined with ", "), `body` (UTF-8 text) and `consumed` (bytes used).
## - `"error"`: `status` (the HTTP status to answer with) and `message`.
static func parse(buffer: PackedByteArray) -> Dictionary:
	var head_end := _find_head_end(buffer)
	if head_end < 0:
		if buffer.size() > MAX_HEADER_BYTES:
			return _error(431, "Request headers too large")
		return {"state": "incomplete", "head_complete": false}
	if head_end > MAX_HEADER_BYTES:
		return _error(431, "Request headers too large")
	var head := buffer.slice(0, head_end - 4).get_string_from_ascii()
	var lines := head.split("\r\n")
	var request_line := lines[0].split(" ")
	if request_line.size() != 3 or request_line[0].is_empty() or not request_line[2].begins_with("HTTP/1."):
		return _error(400, "Malformed request line")
	var method := request_line[0]
	var target := request_line[1]
	if not target.begins_with("/"):
		return _error(400, "Malformed request target")
	var headers := {}
	for i in range(1, lines.size()):
		var line := lines[i]
		if line.is_empty():
			continue
		var colon := line.find(":")
		if colon <= 0 or line[0] == " " or line[0] == "\t":
			return _error(400, "Malformed header line")
		var name := line.substr(0, colon)
		if name.contains(" ") or name.contains("\t"):
			return _error(400, "Malformed header name")
		name = name.to_lower()
		var value := line.substr(colon + 1).strip_edges()
		if headers.has(name):
			if name == "content-length" or name == "host":
				if headers[name] != value:
					return _error(400, "Conflicting %s headers" % name)
				continue
			headers[name] = "%s, %s" % [headers[name], value]
		else:
			headers[name] = value
	if headers.has("expect"):
		return _error(417, "Expect is not supported")
	if headers.has("transfer-encoding"):
		return _error(411, "Chunked bodies are not supported; send Content-Length")
	var path := target.get_slice("?", 0)
	var length := 0
	if headers.has("content-length"):
		var raw: String = headers["content-length"]
		if raw.is_empty() or not raw.is_valid_int() or raw.begins_with("-") or raw.begins_with("+"):
			return _error(400, "Malformed Content-Length")
		length = raw.to_int()
		if length > MAX_BODY_BYTES:
			return _error(413, "Request body too large")
	elif method == "POST":
		return _error(411, "Content-Length required")
	if buffer.size() < head_end + length:
		return {
			"state": "incomplete",
			"head_complete": true,
			"method": method,
			"path": path,
			"target": target,
			"headers": headers,
		}
	var body := buffer.slice(head_end, head_end + length).get_string_from_utf8()
	return {
		"state": "ok",
		"method": method,
		"path": path,
		"target": target,
		"headers": headers,
		"body": body,
		"consumed": head_end + length,
	}


## Serialize a response. `body` is a String (sent as UTF-8) or a PackedByteArray.
## `Content-Length` and `Connection: close` are always added; `headers` must not repeat them.
static func response(status: int, headers: Dictionary = {}, body: Variant = "") -> PackedByteArray:
	var body_bytes: PackedByteArray = body if body is PackedByteArray else str(body).to_utf8_buffer()
	var text := "HTTP/1.1 %d %s\r\n" % [status, REASONS.get(status, "Status")]
	for name in headers:
		text += "%s: %s\r\n" % [name, headers[name]]
	text += "Content-Length: %d\r\n" % body_bytes.size()
	text += "Connection: close\r\n\r\n"
	var out := text.to_utf8_buffer()
	out.append_array(body_bytes)
	return out


## Head of a `text/event-stream` response. The events follow (see `sse_event`), and closing the
## connection ends the stream, so there is no `Content-Length`.
static func stream_head() -> PackedByteArray:
	return ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n"
		+ "Connection: close\r\n\r\n").to_utf8_buffer()


## One server-sent event carrying a JSON text.
static func sse_event(json: String) -> PackedByteArray:
	return ("data: %s\n\n" % json.replace("\r", "").replace("\n", "\ndata: ")).to_utf8_buffer()


## True when a `Host` value names this machine: `localhost`, `127.0.0.1` or `[::1]`, with or
## without a numeric port, case-insensitive.
static func is_local_host(value: String) -> bool:
	var v := value.strip_edges().to_lower()
	if v.is_empty():
		return false
	var host := v
	var port := ""
	if v.begins_with("["):
		var close := v.find("]")
		if close < 0:
			return false
		host = v.substr(0, close + 1)
		var rest := v.substr(close + 1)
		if not rest.is_empty():
			if not rest.begins_with(":"):
				return false
			port = rest.substr(1)
			if port.is_empty():
				return false
	elif v.contains(":"):
		host = v.get_slice(":", 0)
		port = v.substr(host.length() + 1)
		if port.is_empty():
			return false
	if not port.is_empty() and not _is_port(port):
		return false
	return host in LOCAL_HOSTS


## True when an `Origin` value is an http(s) origin on this machine (see is_local_host).
## An empty or `null` origin is not allowed; the caller decides what a missing header means.
static func is_allowed_origin(value: String) -> bool:
	var v := value.strip_edges().to_lower()
	var authority := ""
	if v.begins_with("http://"):
		authority = v.substr("http://".length())
	elif v.begins_with("https://"):
		authority = v.substr("https://".length())
	else:
		return false
	if authority.ends_with("/"):
		authority = authority.substr(0, authority.length() - 1)
	if authority.contains("/") or authority.contains("@"):
		return false
	return is_local_host(authority)


## Byte index just past the `\r\n\r\n` that ends the head, or -1.
static func _find_head_end(buffer: PackedByteArray) -> int:
	var limit := mini(buffer.size(), MAX_HEADER_BYTES + 4)
	var i := buffer.find(13)
	while i >= 0 and i + 3 < limit:
		if buffer[i + 1] == 10 and buffer[i + 2] == 13 and buffer[i + 3] == 10:
			return i + 4
		i = buffer.find(13, i + 1)
	return -1


static func _is_port(text: String) -> bool:
	if text.is_empty() or text.length() > 5:
		return false
	for c in text:
		if c < "0" or c > "9":
			return false
	return text.to_int() <= 65535


static func _error(status: int, message: String) -> Dictionary:
	return {"state": "error", "status": status, "message": message}
