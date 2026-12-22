# test_mcp_http.gd
# Headless tests for McpHttp (spec 063, REQ-003/REQ-014): request parsing across reads,
# header-name case, the limits and the status each one gives, response bytes, and the
# loopback Host / Origin checks. No socket is opened.
# Run: godot --headless --path Godot -s ai/tests/test_mcp_http.gd -- --test
extends TestBase

var _http: GDScript


func suite_name() -> String:
	return "MCP HTTP tests"


func run_tests() -> void:
	_http = load("res://ai/mcp/McpHttp.gd")
	_test_split_request()
	_test_header_case()
	_test_limits_and_errors()
	_test_response()
	_test_event_stream()
	_test_host_and_origin()


func _request(body: String, extra_headers: String = "") -> PackedByteArray:
	var bytes := body.to_utf8_buffer()
	var head := "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:7010\r\nContent-Type: application/json\r\n"
	head += "Content-Length: %d\r\n%s\r\n" % [bytes.size(), extra_headers]
	var out := head.to_utf8_buffer()
	out.append_array(bytes)
	return out


func _test_split_request() -> void:
	var body := "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}"
	var full := _request(body)
	var part1 := full.slice(0, 20)
	var r1: Dictionary = _http.parse(part1)
	_assert(r1.state == "incomplete" and not r1.head_complete, "a partial head is incomplete")
	var head_only := full.slice(0, full.size() - 10)
	var r2: Dictionary = _http.parse(head_only)
	_assert(r2.state == "incomplete" and r2.head_complete, "head without the whole body is incomplete")
	_assert(r2.get("headers", {}).get("host") == "127.0.0.1:7010", "an incomplete request with a complete head exposes its headers")
	var r3: Dictionary = _http.parse(full)
	_assert(r3.state == "ok", "the whole request parses: %s" % [r3])
	_assert(r3.method == "POST" and r3.path == "/mcp", "method and path")
	_assert(r3.body == body, "body is the request body")
	_assert(r3.consumed == full.size(), "consumed counts head and body")
	var query: Dictionary = _http.parse(("GET /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\n\r\n").to_utf8_buffer())
	_assert(query.state == "ok" and query.path == "/mcp" and query.target == "/mcp?x=1", "path drops the query; GET needs no Content-Length")
	var utf: Dictionary = _http.parse(_request("{\"x\":\"Bläser ♪\"}"))
	_assert(utf.state == "ok" and utf.body == "{\"x\":\"Bläser ♪\"}", "Content-Length counts bytes and the body decodes as UTF-8")


func _test_header_case() -> void:
	var raw := "POST /mcp HTTP/1.1\r\nHOST: localhost\r\ncontent-LENGTH: 2\r\nMcp-Method: ping\r\nMCP-PROTOCOL-VERSION: 2026-07-28\r\n\r\n{}"
	var r: Dictionary = _http.parse(raw.to_utf8_buffer())
	_assert(r.state == "ok", "mixed-case header names parse")
	_assert(r.headers.get("host") == "localhost" and r.headers.get("mcp-method") == "ping", "header names are lower-cased")
	_assert(r.headers.get("mcp-protocol-version") == "2026-07-28", "header values keep their case")


func _test_limits_and_errors() -> void:
	var no_length: Dictionary = _http.parse("POST /mcp HTTP/1.1\r\nHost: localhost\r\n\r\n{}".to_utf8_buffer())
	_assert(no_length.state == "error" and no_length.status == 411, "POST without Content-Length gives 411")
	var chunked: Dictionary = _http.parse("POST /mcp HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n".to_utf8_buffer())
	_assert(chunked.state == "error" and chunked.status == 411, "a chunked body gives 411")
	var expect: Dictionary = _http.parse(_request("{}", "Expect: 100-continue\r\n"))
	_assert(expect.state == "error" and expect.status == 417, "Expect gives 417")
	var big_head := "POST /mcp HTTP/1.1\r\nX-Pad: %s\r\n" % "a".repeat(_http.MAX_HEADER_BYTES)
	var unfinished: Dictionary = _http.parse(big_head.to_utf8_buffer())
	_assert(unfinished.state == "error" and unfinished.status == 431, "an unterminated head over 16 KiB gives 431")
	var finished: Dictionary = _http.parse((big_head + "Content-Length: 0\r\n\r\n").to_utf8_buffer())
	_assert(finished.state == "error" and finished.status == 431, "a complete head over 16 KiB gives 431")
	var just_under := "POST /mcp HTTP/1.1\r\nContent-Length: 2\r\nX-Pad: %s\r\n\r\n{}" % "a".repeat(_http.MAX_HEADER_BYTES - 80)
	_assert(_http.parse(just_under.to_utf8_buffer()).state == "ok", "a head just under 16 KiB parses")
	var huge := "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: %d\r\n\r\n" % (_http.MAX_BODY_BYTES + 1)
	var too_big: Dictionary = _http.parse(huge.to_utf8_buffer())
	_assert(too_big.state == "error" and too_big.status == 413, "a body over 4 MiB gives 413 before it arrives")
	var at_limit := "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: %d\r\n\r\n" % _http.MAX_BODY_BYTES
	_assert(_http.parse(at_limit.to_utf8_buffer()).state == "incomplete", "a 4 MiB body is accepted (waits for the bytes)")
	for garbage in ["hello\r\n\r\n", "POST /mcp\r\n\r\n", "POST mcp HTTP/1.1\r\n\r\n", "POST /mcp HTTP/1.1\r\nno colon here\r\n\r\n",
			"POST /mcp HTTP/1.1\r\nContent-Length: abc\r\n\r\n", "POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n",
			"POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n", "POST /mcp HTTP/1.1\r\n folded: x\r\n\r\n"]:
		var g: Dictionary = _http.parse(garbage.to_utf8_buffer())
		_assert(g.state == "error" and g.status == 400, "garbage gives 400: %s" % garbage.c_escape())


func _test_response() -> void:
	var bytes: PackedByteArray = _http.response(200, {"Content-Type": "application/json"}, "{\"a\":\"ä\"}")
	var text := bytes.get_string_from_utf8()
	_assert(text.begins_with("HTTP/1.1 200 OK\r\n"), "status line")
	_assert(text.contains("\r\nContent-Type: application/json\r\n"), "caller headers are written")
	_assert(text.contains("\r\nContent-Length: 10\r\n"), "Content-Length counts UTF-8 bytes")
	_assert(text.contains("\r\nConnection: close\r\n\r\n"), "every response closes the connection")
	_assert(text.ends_with("\r\n\r\n{\"a\":\"ä\"}"), "body follows the blank line")
	var empty := (_http.response(202) as PackedByteArray).get_string_from_utf8()
	_assert(empty.begins_with("HTTP/1.1 202 Accepted\r\n") and empty.contains("Content-Length: 0\r\n") and empty.ends_with("\r\n\r\n"), "202 has no body")
	var allow := (_http.response(405, {"Allow": "POST"}) as PackedByteArray).get_string_from_utf8()
	_assert(allow.begins_with("HTTP/1.1 405 Method Not Allowed\r\n") and allow.contains("Allow: POST\r\n"), "405 with Allow")


func _test_event_stream() -> void:
	var head: String = (_http.stream_head() as PackedByteArray).get_string_from_utf8()
	_assert(head == "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n",
		"the stream head has no Content-Length and ends with a blank line: %s" % head.c_escape())
	_assert((_http.sse_event("{\"a\":\"ä\"}") as PackedByteArray).get_string_from_utf8() == "data: {\"a\":\"ä\"}\n\n", "one event is a data line and a blank line, in UTF-8")
	_assert((_http.sse_event("{\n}") as PackedByteArray).get_string_from_utf8() == "data: {\ndata: }\n\n", "a line break becomes a second data line")


func _test_host_and_origin() -> void:
	for host in ["localhost", "127.0.0.1", "[::1]", "localhost:7010", "127.0.0.1:7010", "[::1]:7010", "LocalHost:80"]:
		_assert(_http.is_local_host(host), "host accepted: %s" % host)
	for host in ["", "evil.example", "127.0.0.1.evil.example", "localhost.evil.example", "evil.example:7010",
			"127.0.0.1.evil.example:7010", "127.0.0.2", "::1", "[::1]x", "localhost:", "localhost:abc", "localhost:99999", "0.0.0.0"]:
		_assert(not _http.is_local_host(host), "host refused: %s" % host)
	for origin in ["http://localhost", "http://127.0.0.1", "http://[::1]", "http://localhost:7010", "https://127.0.0.1:7010",
			"http://[::1]:5173", "http://localhost/"]:
		_assert(_http.is_allowed_origin(origin), "origin accepted: %s" % origin)
	for origin in ["", "null", "https://evil.example", "http://127.0.0.1.evil.example", "http://127.0.0.1.evil.example:7010",
			"http://localhost.evil.example", "file://localhost", "localhost", "http://user@evil.example", "http://localhost@evil.example"]:
		_assert(not _http.is_allowed_origin(origin), "origin refused: %s" % origin)
