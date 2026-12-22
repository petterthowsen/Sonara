# McpProtocol.gd
# JSON-RPC and MCP for the MCP server (spec 063): takes one POST body and its HTTP headers,
# returns the HTTP status and JSON body to send. Serves both protocol eras on one endpoint —
# 2026-07-28 (stateless; version in params._meta, header checks, server/discover) and the
# legacy initialize handshake (2025-11-25 and earlier). Tools come from the same
# ToolRegistry as the built-in assistant and run one at a time behind the shared ToolGate,
# each call in one "Assistant" undo macro. No socket here; McpServer does the I/O.
class_name McpProtocol extends RefCounted

## After every handled message (requests, notifications and rejected ones). `tool_name` is
## set for `tools/call`; `ok` is false for a JSON-RPC error or a tool error; `client_name`
## is the client's name when this message carried one (modern `_meta` clientInfo, or legacy
## `initialize` clientInfo), else "".
signal request_handled(method: String, tool_name: String, ok: bool, msec: int, client_name: String)

## The current (stateless) protocol revision.
const MODERN_VERSION := "2026-07-28"
## Versions answered through the legacy `initialize` handshake, newest first.
const LEGACY_VERSIONS: PackedStringArray = ["2025-11-25", "2025-06-18", "2025-03-26"]
## Every version this server speaks (server/discover and the -32022 error data).
const SUPPORTED_VERSIONS: PackedStringArray = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"]

const META_PROTOCOL_VERSION := "io.modelcontextprotocol/protocolVersion"
const META_CLIENT_INFO := "io.modelcontextprotocol/clientInfo"
const META_SERVER_INFO := "io.modelcontextprotocol/serverInfo"

const SERVER_NAME := "sonara"
## Cache hint on cacheable modern results (tools/list, server/discover).
const TTL_MS := 60000
const CACHE_SCOPE := "private"
## Undo label of each tool call's macro, the same as the built-in assistant's batches.
const MACRO_LABEL := "Assistant"

const PARSE_ERROR := -32700
const INVALID_REQUEST := -32600
const METHOD_NOT_FOUND := -32601
const INVALID_PARAMS := -32602
const HEADER_MISMATCH := -32020
const UNSUPPORTED_PROTOCOL_VERSION := -32022

## Least time between two progress notifications of one call.
const PROGRESS_INTERVAL_MSEC := 500

const _BASE64_PREFIX := "=?base64?"
const _BASE64_SUFFIX := "?="

var registry: ToolRegistry
var gate: ToolGate
## Tools only the MCP server has (`get_project_context`), listed after the registry's.
var extra_tools: Array = []
## Returns the connection instructions (String). Called for each initialize / discover.
var guide: Callable

## The `tools/call` requests being handled, waiting ones included: `{id, call: ToolCall}`.
var _in_flight: Array[Dictionary] = []


## `registry` and `gate` are the built-in assistant's (`Assistant.registry`,
## `Assistant.tool_gate`). `context` feeds the overview tool and the default guide;
## `guide_source` overrides the instructions (tests pass the shipped template through it).
func _init(p_registry: ToolRegistry, p_gate: ToolGate, context: PromptContext = null, guide_source: Callable = Callable()) -> void:
	registry = p_registry
	gate = p_gate
	var ctx := context if context else PromptContext.new()
	extra_tools = [ProjectContextTool.new(ctx)]
	guide = guide_source if guide_source.is_valid() else func() -> String: return McpGuide.instructions(ctx)


## Handle one POST body. `headers` uses lower-cased names (as McpHttp.parse gives them; other
## casing is lowered here). Returns `{status: int, body: String}`; `body` is JSON, or "" for
## a `202`. Awaits the tool when the message is a `tools/call`; cancelling `call` keeps a waiting
## tool from running and stops one that listens to it. `send` takes the JSON text of a message to
## deliver before the reply (progress, when the client asked for it).
func handle(headers: Dictionary, body_text: String, call: ToolCall = null, send: Callable = Callable()) -> Dictionary:
	var started := Time.get_ticks_msec()
	var h := {}
	for key in headers:
		h[str(key).to_lower()] = str(headers[key])
	var json := JSON.new()
	if json.parse(body_text) != OK:
		return _finish(started, "", "", "", _error_reply(400, null, PARSE_ERROR, "Parse error: %s" % json.get_error_message()))
	var msg = json.data
	if msg is Array:
		return _finish(started, "", "", "", _error_reply(400, null, INVALID_REQUEST, "Batch requests are not supported"))
	if not msg is Dictionary:
		return _finish(started, "", "", "", _error_reply(400, null, INVALID_REQUEST, "Request must be a JSON object"))
	var has_id: bool = msg.has("id")
	var id = _clean_id(msg.get("id")) if has_id else null
	if has_id and not (id is String or id is int or id is float):
		return _finish(started, "", "", "", _error_reply(400, null, INVALID_REQUEST, "id must be a string or a number"))
	if msg.get("jsonrpc") != "2.0" or not msg.get("method") is String or str(msg.method).is_empty():
		return _finish(started, "", "", "", _error_reply(400, id, INVALID_REQUEST, "Not a JSON-RPC 2.0 request or notification"))
	var method: String = msg.method
	if msg.has("params") and not msg.params is Dictionary:
		return _finish(started, method, "", "", _error_reply(400, id, INVALID_PARAMS, "params must be an object"))
	var params: Dictionary = msg.get("params", {})
	var meta = params.get("_meta")
	var modern: bool = meta is Dictionary and meta.has(META_PROTOCOL_VERSION)
	var client_name := _client_name(method, params, meta)

	var invalid := _validate_modern(h, method, params, meta, id) if modern else _validate_legacy(h, method, id)
	if not invalid.is_empty():
		return _finish(started, method, "", client_name, invalid)

	if not has_id:
		# Other notifications (notifications/initialized, …) need no action.
		if method == "notifications/cancelled":
			_cancel_request(_clean_id(params.get("requestId")))
		return _finish(started, method, "", client_name, {"status": 202, "body": ""})

	match method:
		"server/discover" when modern:
			return _finish(started, method, "", client_name, _result_reply(id, _discover_result()))
		"initialize" when not modern:
			return _finish(started, method, "", client_name, _result_reply(id, _initialize_result(params)))
		"ping":
			return _finish(started, method, "", client_name, _result_reply(id, _decorate({}, modern, false)))
		"tools/list":
			return _finish(started, method, "", client_name, _result_reply(id, _decorate({"tools": tool_entries()}, modern, true)))
		"tools/call":
			var tool_name := str(params.get("name", "")) if params.get("name") is String else ""
			var tool := _find_tool(tool_name)
			if tool == null:
				var shown := tool_name if not tool_name.is_empty() else str(params.get("name", ""))
				return _finish(started, method, tool_name, client_name, _error_reply(200, id, INVALID_PARAMS, "Unknown tool: %s" % shown))
			if params.has("arguments") and not params.arguments is Dictionary:
				return _finish(started, method, tool_name, client_name, _error_reply(200, id, INVALID_PARAMS, "Invalid params for tools/call: 'arguments' must be an object"))
			var args: Dictionary = params.get("arguments", {})
			if call == null:
				call = ToolCall.new()
			var entry := {"id": id, "call": call}
			_in_flight.append(entry)
			var on_progress := _progress_sender(h, meta, call, send)
			if on_progress.is_valid():
				call.progressed.connect(on_progress)
			var result: Dictionary = await _run_tool(tool, args, call)
			if on_progress.is_valid():
				call.progressed.disconnect(on_progress)
			_remove_in_flight(entry)
			var call_result := _decorate({
				"content": [{"type": "text", "text": AiTool.to_model_content(result)}],
				"isError": not bool(result.get("ok", false)),
			}, modern, false)
			var reply := _result_reply(id, call_result)
			reply["ok"] = bool(result.get("ok", false))
			return _finish(started, method, tool_name, client_name, reply)
	return _finish(started, method, "", client_name, _error_reply(404 if modern else 200, id, METHOD_NOT_FOUND, "Method not found: %s" % method))


## MCP `Tool` entries: every registry tool in registration order, then the extra tools.
func tool_entries() -> Array:
	var out: Array = []
	for tool in _all_tools():
		out.append({
			"name": tool.get_name(),
			"description": tool.get_description(),
			"inputSchema": tool.get_parameters(),
			"annotations": {"readOnlyHint": tool.is_read_only(), "openWorldHint": false},
		})
	return out


func _all_tools() -> Array:
	var out: Array = registry.get_tools() if registry else []
	out.append_array(extra_tools)
	return out


func _find_tool(tool_name: String) -> AiTool:
	if tool_name.is_empty():
		return null
	if registry and registry.get_tool(tool_name):
		return registry.get_tool(tool_name)
	for tool in extra_tools:
		if tool is AiTool and tool.get_name() == tool_name:
			return tool
	return null


## Cancel the call in flight with this JSON-RPC id. There are no sessions, so two clients can use
## the same id; then nothing is cancelled rather than perhaps the wrong call.
func _cancel_request(id: Variant) -> void:
	var matches := _in_flight.filter(func(e: Dictionary) -> bool: return typeof(e.id) == typeof(id) and e.id == id)
	if matches.size() == 1:
		matches[0].call.cancel()


## Remove by identity: two entries can hold equal values.
func _remove_in_flight(entry: Dictionary) -> void:
	for i in _in_flight.size():
		if is_same(_in_flight[i], entry):
			_in_flight.remove_at(i)
			return


## Handler for `call.progressed` that passes `notifications/progress` messages to `send`, or an
## invalid Callable when the client did not ask for progress or cannot take a stream.
func _progress_sender(h: Dictionary, meta: Variant, call: ToolCall, send: Callable) -> Callable:
	var token: Variant = _clean_id(meta.get("progressToken")) if meta is Dictionary else null
	if not (token is String or token is int or token is float):
		return Callable()
	if not send.is_valid() or not _accepts_stream(str(h.get("accept", ""))):
		return Callable()
	var last := {"fraction": -1.0, "msec": 0}
	return func(fraction: float, message: String) -> void:
		var now := Time.get_ticks_msec()
		if call.is_cancelled() or fraction <= last.fraction:
			return
		if last.fraction >= 0.0 and now - last.msec < PROGRESS_INTERVAL_MSEC:
			return
		last.fraction = fraction
		last.msec = now
		send.call(JSON.stringify({"jsonrpc": "2.0", "method": "notifications/progress", "params": {
			"progressToken": token, "progress": fraction, "total": 1, "message": message}}))


static func _accepts_stream(accept: String) -> bool:
	for part in accept.split(","):
		if part.get_slice(";", 0).strip_edges().to_lower() == "text/event-stream":
			return true
	return false


## Run one tool behind the gate, inside one undo macro. A call cancelled while it waited for the
## gate does not run. Never throws.
func _run_tool(tool: AiTool, args: Dictionary, call: ToolCall) -> Dictionary:
	if gate:
		await gate.acquire()
	if call.is_cancelled():
		if gate:
			gate.release()
		return AiTool.fail("Cancelled before it ran; nothing was changed")
	var hist := HistoryUtil.history()
	if hist:
		hist.begin_macro(MACRO_LABEL)
	var result
	if registry and registry.get_tool(tool.get_name()) == tool:
		result = await registry.execute(tool.get_name(), args, call)
	else:
		result = await tool.execute(args)
	if hist:
		hist.end_macro()
	if gate:
		gate.release()
	if result is Dictionary:
		return result
	return AiTool.fail("Tool %s returned a non-dict result" % tool.get_name())


## 2026-07-28 checks: the version header against `_meta`, the version itself, `Mcp-Method`,
## and `Mcp-Name` for tools/call. Empty when the request passes, else the error reply.
func _validate_modern(h: Dictionary, method: String, params: Dictionary, meta: Dictionary, id) -> Dictionary:
	var body_version = meta.get(META_PROTOCOL_VERSION)
	if not h.has("mcp-protocol-version"):
		return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: MCP-Protocol-Version header is missing")
	var header_version: String = h["mcp-protocol-version"]
	if not _is_header_safe(header_version) or header_version != str(body_version):
		return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: MCP-Protocol-Version header value '%s' does not match body value '%s'" % [header_version, str(body_version)])
	if not body_version is String or body_version != MODERN_VERSION:
		return _error_reply(400, id, UNSUPPORTED_PROTOCOL_VERSION, "Unsupported protocol version", {
			"supported": Array(SUPPORTED_VERSIONS),
			"requested": str(body_version),
		})
	if not h.has("mcp-method"):
		return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: Mcp-Method header is missing")
	if not _is_header_safe(h["mcp-method"]) or h["mcp-method"] != method:
		return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: Mcp-Method header value '%s' does not match body value '%s'" % [h["mcp-method"], method])
	if method == "tools/call":
		if not h.has("mcp-name"):
			return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: Mcp-Name header is missing")
		var decoded = decode_header_value(h["mcp-name"])
		if decoded == null or decoded != str(params.get("name", "")):
			return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: Mcp-Name header value '%s' does not match body value '%s'" % [h["mcp-name"], str(params.get("name", ""))])
	return {}


## Legacy checks: a version header, when sent after initialize, must be a legacy version.
## A header naming 2026-07-28 without `_meta` in the body is a header mismatch.
func _validate_legacy(h: Dictionary, method: String, id) -> Dictionary:
	if method == "initialize" or not h.has("mcp-protocol-version"):
		return {}
	var header_version: String = h["mcp-protocol-version"]
	if header_version in LEGACY_VERSIONS:
		return {}
	if header_version == MODERN_VERSION:
		return _error_reply(400, id, HEADER_MISMATCH, "Header mismatch: MCP-Protocol-Version is %s but params._meta has no %s" % [MODERN_VERSION, META_PROTOCOL_VERSION])
	return _error_reply(400, id, UNSUPPORTED_PROTOCOL_VERSION, "Unsupported protocol version", {
		"supported": Array(SUPPORTED_VERSIONS),
		"requested": header_version,
	})


## Decode an `Mcp-Name` value: plain header-safe ASCII as is, or the `=?base64?…?=` sentinel
## form as UTF-8. null when the value has invalid characters or bad Base64.
static func decode_header_value(value: String) -> Variant:
	if not _is_header_safe(value):
		return null
	if value.begins_with(_BASE64_PREFIX) and value.ends_with(_BASE64_SUFFIX) and value.length() >= _BASE64_PREFIX.length() + _BASE64_SUFFIX.length():
		var encoded := value.substr(_BASE64_PREFIX.length(), value.length() - _BASE64_PREFIX.length() - _BASE64_SUFFIX.length())
		if encoded.is_empty():
			return ""
		var bytes := Marshalls.base64_to_raw(encoded)
		if bytes.is_empty():
			return null
		return bytes.get_string_from_utf8()
	return value


## Visible ASCII, space and tab only (RFC 9110 field values).
static func _is_header_safe(value: String) -> bool:
	for i in value.length():
		var c := value.unicode_at(i)
		if c != 9 and (c < 32 or c > 126):
			return false
	return true


func _discover_result() -> Dictionary:
	var result := {
		"supportedVersions": Array(SUPPORTED_VERSIONS),
		"capabilities": {"tools": {}},
		"instructions": _instructions(),
		"_meta": {META_SERVER_INFO: _server_info()},
	}
	return _decorate(result, true, true)


func _initialize_result(params: Dictionary) -> Dictionary:
	var requested := str(params.get("protocolVersion", ""))
	return {
		"protocolVersion": requested if requested in LEGACY_VERSIONS else LEGACY_VERSIONS[0],
		"capabilities": {"tools": {}},
		"serverInfo": _server_info(),
		"instructions": _instructions(),
	}


func _server_info() -> Dictionary:
	return {"name": SERVER_NAME, "version": BuildInfo.version()}


func _instructions() -> String:
	if guide.is_valid():
		return str(guide.call())
	return ""


## Modern results carry `resultType`; cacheable ones also `ttlMs` and `cacheScope`.
func _decorate(result: Dictionary, modern: bool, cacheable: bool) -> Dictionary:
	if not modern:
		return result
	result["resultType"] = "complete"
	if cacheable:
		result["ttlMs"] = TTL_MS
		result["cacheScope"] = CACHE_SCOPE
	return result


## Client name from modern `_meta` clientInfo or legacy `initialize` clientInfo, else "".
func _client_name(method: String, params: Dictionary, meta) -> String:
	var info = null
	if meta is Dictionary and meta.get(META_CLIENT_INFO) is Dictionary:
		info = meta[META_CLIENT_INFO]
	elif method == "initialize" and params.get("clientInfo") is Dictionary:
		info = params.clientInfo
	if info is Dictionary and info.get("name") is String:
		return info.name
	return ""


## JSON numbers parse as floats; give integral ids back as integers so `1` echoes as `1`.
func _clean_id(id: Variant) -> Variant:
	if id is float and is_finite(id) and id == floorf(id) and absf(id) < 9.0e15:
		return int(id)
	return id


func _result_reply(id, result: Dictionary) -> Dictionary:
	return {"status": 200, "body": JSON.stringify({"jsonrpc": "2.0", "id": id, "result": result}), "ok": true}


## A JSON-RPC error reply. `id` null leaves the member out (parse errors, unknown ids).
func _error_reply(status: int, id, code: int, message: String, data: Variant = null) -> Dictionary:
	var error := {"code": code, "message": message}
	if data != null:
		error["data"] = data
	var msg := {"jsonrpc": "2.0", "error": error}
	if id != null:
		msg["id"] = id
	return {"status": status, "body": JSON.stringify(msg), "ok": false}


## Emit request_handled and strip the internal `ok` flag from the reply.
func _finish(started: int, method: String, tool_name: String, client_name: String, reply: Dictionary) -> Dictionary:
	var ok: bool = reply.get("ok", true)
	request_handled.emit(method, tool_name, ok, Time.get_ticks_msec() - started, client_name)
	return {"status": reply.status, "body": reply.body}
