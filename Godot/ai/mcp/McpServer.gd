# McpServer.gd
# The MCP server's socket layer (spec 063): a child node of the Assistant autoload that listens
# on 127.0.0.1 with TCPServer, reads one HTTP request per connection (McpHttp), hands the POST
# body to McpProtocol and writes the reply, then closes the connection. Polls in _process only
# while running. Follows the `ai/mcp/*` settings and never listens in test mode (REQ-018).
class_name McpServer extends Node

## Running state, address or last start error changed.
signal status_changed()
## A request arrived, or the active client went idle (five minutes after its last request).
signal activity_changed()

const ENABLED_KEY := "ai/mcp/enabled"
const PORT_KEY := "ai/mcp/port"
const DEFAULT_PORT := 7010
const BIND_ADDRESS := "127.0.0.1"
const ENDPOINT := "/mcp"
## Further connections are closed straight away.
const MAX_CONNECTIONS := 16
## A connection that has not delivered a complete request by then gets 408.
const REQUEST_TIMEOUT_MSEC := 10000
## A client counts as active this long after its last request (REQ-016).
const ACTIVE_WINDOW_MSEC := 5 * 60 * 1000
## Name shown for an active client that never sent clientInfo.
const UNNAMED_CLIENT := "MCP client"
## Longest tool name written to the log (names of unknown tools come from the client).
const MAX_LOGGED_NAME := 64

enum ConnState { READING, HANDLING, WRITING }

## One open HTTP connection.
class Connection extends RefCounted:
	var peer: StreamPeerTCP
	var buffer := PackedByteArray()
	var opened_msec := 0
	var state := ConnState.READING
	var head_checked := false
	var out := PackedByteArray()
	var out_pos := 0
	## Peer gone, or the server stopped, while the request was being handled.
	var dropped := false

	func _init(p_peer: StreamPeerTCP) -> void:
		peer = p_peer
		opened_msec = Time.get_ticks_msec()


var logger := Log.make("McpServer")
var protocol: McpProtocol

var _server: TCPServer = null
var _port := 0
var _last_error := ""
var _connections: Array[Connection] = []
var _client_name := ""
var _last_request_msec := -1
var _last_tool := ""
var _was_active := false


## Shares the built-in assistant's registry, gate and prompt context.
func _init(registry: ToolRegistry = null, gate: ToolGate = null, context: PromptContext = null) -> void:
	protocol = McpProtocol.new(registry, gate, context)
	protocol.request_handled.connect(_on_request_handled)


func _ready() -> void:
	set_process(false)
	var settings := _settings()
	if settings and not settings.setting_changed.is_connected(_on_setting_changed):
		settings.setting_changed.connect(_on_setting_changed)
	apply_settings()


func _exit_tree() -> void:
	stop()


## Start or stop to match `ai/mcp/enabled` and `ai/mcp/port`.
func apply_settings() -> void:
	if is_enabled_in_settings():
		if not is_running() or _port != get_configured_port():
			start()
	else:
		stop()


## Listen on 127.0.0.1 at the configured port (restarting if already running). Returns the
## listen error; the reason is kept in get_last_error() and logged. Never listens in test mode.
func start() -> Error:
	_close_listener()
	var port := get_configured_port()
	if Utils.is_test_mode():
		_set_error("The MCP server does not run in test mode.")
		return ERR_UNAVAILABLE
	var server := TCPServer.new()
	var err := server.listen(port, BIND_ADDRESS)
	if err != OK:
		var reason := "Port %d is in use." % port if err == ERR_ALREADY_IN_USE \
			else "Could not listen on %s:%d (%s)." % [BIND_ADDRESS, port, error_string(err)]
		logger.warn("MCP server failed to start: %s" % reason)
		_set_error(reason)
		return err
	_server = server
	_port = port
	_last_error = ""
	set_process(true)
	logger.info("MCP server listening at %s" % get_url())
	status_changed.emit()
	return OK


## Stop listening and close every open connection. Tool calls in progress finish; their
## results are dropped.
func stop() -> void:
	var was_running := is_running()
	_close_listener()
	var had_error := not _last_error.is_empty()
	_last_error = ""
	if was_running:
		logger.info("MCP server stopped")
	if was_running or had_error:
		status_changed.emit()


func is_running() -> bool:
	return _server != null and _server.is_listening()


## Endpoint URL for the configured port (also while stopped, for display).
func get_url() -> String:
	return url_for(get_configured_port())


## Why the last start failed; "" when running, stopped normally, or never started.
func get_last_error() -> String:
	return _last_error


## Name of the client that made a request in the last five minutes, or "".
func get_active_client() -> String:
	if not _is_active():
		return ""
	return _client_name if not _client_name.is_empty() else UNNAMED_CLIENT


## Name of the last tool a client called, or "".
func get_last_tool() -> String:
	return _last_tool


## Open connections (for tests and diagnostics).
func get_connection_count() -> int:
	return _connections.size()


func is_enabled_in_settings() -> bool:
	var settings := _settings()
	return settings != null and bool(settings.get_value(ENABLED_KEY))


func get_configured_port() -> int:
	var settings := _settings()
	var port := int(settings.get_value(PORT_KEY)) if settings else DEFAULT_PORT
	return port if port > 0 and port <= 65535 else DEFAULT_PORT


## `http://127.0.0.1:<port>/mcp`.
static func url_for(port: int) -> String:
	return "http://%s:%d%s" % [BIND_ADDRESS, port, ENDPOINT]


## The `.mcp.json` text for a client: one HTTP server entry named "sonara" (the format Claude
## Code reads from `.mcp.json` and `claude mcp add-json`).
static func client_config(url: String) -> String:
	var config := {"mcpServers": {McpProtocol.SERVER_NAME: {"type": "http", "url": url}}}
	return JSON.stringify(config, "  ", false)


## Status line for the settings page: "Off", "Running", or the failure reason.
static func status_text(enabled: bool, running: bool, error: String) -> String:
	if running:
		return "Running"
	if not error.is_empty():
		return error
	if enabled:
		return "Starting…"
	return "Off"


func _process(_delta: float) -> void:
	if not is_running():
		set_process(false)
		return
	_accept()
	for conn in _connections.duplicate():
		_poll_connection(conn)
	var active := _is_active()
	if active != _was_active:
		_was_active = active
		activity_changed.emit()


func _accept() -> void:
	while _server.is_connection_available():
		var peer := _server.take_connection()
		if peer == null:
			return
		if _connections.size() >= MAX_CONNECTIONS:
			peer.disconnect_from_host()
			continue
		_connections.append(Connection.new(peer))


func _poll_connection(conn: Connection) -> void:
	conn.peer.poll()
	var connected := conn.peer.get_status() == StreamPeerTCP.STATUS_CONNECTED
	match conn.state:
		ConnState.READING:
			if not connected:
				_close(conn)
				return
			_read(conn)
			if conn.state == ConnState.READING and Time.get_ticks_msec() - conn.opened_msec > REQUEST_TIMEOUT_MSEC:
				_respond(conn, 408)
		ConnState.HANDLING:
			if not connected:
				# Let the tool finish; its result is dropped (design: no cancel on hang-up).
				conn.dropped = true
				_connections.erase(conn)
		ConnState.WRITING:
			if not connected:
				_close(conn)
				return
			_write(conn)


func _read(conn: Connection) -> void:
	var available := conn.peer.get_available_bytes()
	if available > 0:
		var got: Array = conn.peer.get_partial_data(available)
		if got[0] != OK:
			_close(conn)
			return
		conn.buffer.append_array(got[1])
	if conn.buffer.is_empty():
		return
	var parsed := McpHttp.parse(conn.buffer)
	match parsed.state:
		"error":
			_respond(conn, int(parsed.status))
			return
		"incomplete":
			if parsed.get("head_complete", false) and not conn.head_checked:
				conn.head_checked = true
				var refused := _check_head(parsed)
				if not refused.is_empty():
					_respond(conn, refused.status, refused.get("headers", {}))
			return
		"ok":
			if not conn.head_checked:
				conn.head_checked = true
				var refused := _check_head(parsed)
				if not refused.is_empty():
					_respond(conn, refused.status, refused.get("headers", {}))
					return
			_serve(conn, parsed.headers, parsed.body)


## Host, Origin, path and method checks on a parsed head. {} when the request may proceed,
## else `{status, headers}` to answer with.
static func check_head(method: String, path: String, headers: Dictionary) -> Dictionary:
	if headers.has("origin") and not McpHttp.is_allowed_origin(str(headers["origin"])):
		return {"status": 403}
	if not McpHttp.is_local_host(str(headers.get("host", ""))):
		return {"status": 403}
	if path != ENDPOINT:
		return {"status": 404}
	if method != "POST":
		return {"status": 405, "headers": {"Allow": "POST"}}
	return {}


func _check_head(parsed: Dictionary) -> Dictionary:
	return check_head(str(parsed.method), str(parsed.path), parsed.headers)


## Run one request through the protocol (awaits tool calls), then queue the response.
func _serve(conn: Connection, headers: Dictionary, body: String) -> void:
	conn.state = ConnState.HANDLING
	var reply: Dictionary = await protocol.handle(headers, body)
	if conn.dropped or not _connections.has(conn):
		conn.peer.disconnect_from_host()
		return
	var reply_body := str(reply.get("body", ""))
	var reply_headers := {}
	if not reply_body.is_empty():
		reply_headers["Content-Type"] = "application/json"
	_respond(conn, int(reply.get("status", 500)), reply_headers, reply_body)


func _respond(conn: Connection, status: int, headers: Dictionary = {}, body: String = "") -> void:
	conn.out = McpHttp.response(status, headers, body)
	conn.out_pos = 0
	conn.state = ConnState.WRITING
	_write(conn)


## Send what the socket takes now; close once the whole response is out.
func _write(conn: Connection) -> void:
	if conn.out_pos < conn.out.size():
		var sent: Array = conn.peer.put_partial_data(conn.out.slice(conn.out_pos))
		if sent[0] != OK and sent[0] != ERR_BUSY:
			_close(conn)
			return
		conn.out_pos += int(sent[1])
	if conn.out_pos >= conn.out.size():
		# Read whatever the client still sent, so closing does not reset the connection.
		var extra := conn.peer.get_available_bytes()
		if extra > 0:
			conn.peer.get_partial_data(extra)
		_close(conn)


func _close(conn: Connection) -> void:
	conn.peer.disconnect_from_host()
	_connections.erase(conn)


func _close_listener() -> void:
	for conn in _connections:
		if conn.state == ConnState.HANDLING:
			conn.dropped = true
		else:
			conn.peer.disconnect_from_host()
	_connections.clear()
	if _server:
		_server.stop()
	_server = null
	set_process(false)
	_last_request_msec = -1
	if _was_active:
		_was_active = false
		activity_changed.emit()


func _set_error(reason: String) -> void:
	_server = null
	_last_error = reason
	set_process(false)
	status_changed.emit()


func _is_active() -> bool:
	return _last_request_msec >= 0 and Time.get_ticks_msec() - _last_request_msec < ACTIVE_WINDOW_MSEC


## One log line per tool call: name, outcome, milliseconds — never arguments or results.
func _on_request_handled(method: String, tool_name: String, ok: bool, msec: int, client_name: String) -> void:
	_last_request_msec = Time.get_ticks_msec()
	if not client_name.is_empty():
		_client_name = client_name
	if method == "tools/call":
		var shown := tool_name.left(MAX_LOGGED_NAME) if not tool_name.is_empty() else "(unknown tool)"
		if not tool_name.is_empty():
			_last_tool = shown
		logger.info("MCP tool %s %s in %d ms" % [shown, "ok" if ok else "failed", msec])
	_was_active = _is_active()
	activity_changed.emit()


func _on_setting_changed(key: String, _value) -> void:
	if key == ENABLED_KEY or key == PORT_KEY:
		apply_settings()


func _settings() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	return tree.root.get_node_or_null("Settings") if tree else null
