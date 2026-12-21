# MCP Server — Design

Implements [requirements.md](./requirements.md).

## Context

- `Godot/ai/Assistant.gd` — the `Assistant` autoload. Owns `registry: ToolRegistry`,
  `prompt_context: PromptContext` and the OpenRouter `client` (a child node it creates in
  `_ready`). `_run_turn()` wraps each batch of tool calls in
  `HistoryUtil.history().begin_macro("Assistant")` / `end_macro()` and calls
  `registry.execute(name, args)`.
- `Godot/ai/tools/ToolRegistry.gd` — `register`, `get_tool`, `execute` (awaited, never
  throws, returns `{ok, data|text|error}`), `get_openrouter_tools()`, `create_default()` (41
  tools). Nothing in it knows about OpenRouter except the schema export.
- `Godot/ai/tools/AiTool.gd` — `get_name`, `get_description`, `get_parameters` (JSON
  Schema), `execute`, `to_openrouter`, and `to_model_content(result)`, which produces the
  exact text the model sees (`Error: …` for failures). There is no `is_read_only()`; the
  subsystem doc claims one.
- `Godot/ai/prompt/PromptTemplate.gd` — `load_text()` reads the user-editable
  `~/.config/sonara/aichat/system_prompt.md` (copied once from
  `res://ai/prompt/system_prompt.md`), `referenced_names`, `expand`, `render(context)`.
  The shipped template has two top-level sections: `# Instructions` (static guidance plus
  `{user_instructions}`) and `# Project` (live state).
- `Godot/ai/prompt/PromptContext.gd` — the `{variable}` providers (`tracks`, `clips`,
  `mixer`, `devices`, `markers`, `playhead`, `range`, `user_instructions`, …).
- `Godot/ai/chat/SelectionContext.gd` — `collect(editor)` returns the composer's badge
  items; each item's `text` is the model-facing line.
- `Godot/history/CommandHistory.gd` — `begin_macro` / `end_macro` nest by depth; an empty
  macro is not pushed, so wrapping a read-only tool costs nothing.
- `Godot/settings/Settings.gd` — `_register(Setting.new(key, label, Type, default,
  CATEGORY_AI, description)).sub(…).range(…).scene(…)`, `get_value`, `setting_changed(key,
  value)`. Values apply when the Settings dialog is applied (`SettingsDialog.gd`).
  `Setting.scene()` swaps in a custom control that implements `setup(setting, value)`,
  `set_value`, `get_value` and `value_edited` (see `Godot/settings/SettingRow.gd`;
  `AudioSettingControl.tscn` is the existing example).
- `Godot/ai/ui/AssistantPanel.tscn` / `.gd` — the right-dock panel; its `Content/Meta` row
  holds `ModelLabel` and `Cancel`.
- `Godot/core/Utils.gd` `is_test_mode()`, `Godot/support/Log.gd` `Log.make(name)`,
  `Godot/core/BuildInfo.gd` `version()`.
- `Godot/addons/godot_ai` is the *editor's* MCP plugin for developing Sonara. It is unrelated
  and untouched.

MCP itself: the current specification revision is **2026-07-28**. It is stateless — the
`initialize` handshake is gone, every request carries its protocol version in
`params._meta`, and `server/discover` replaces it for capabilities and instructions. Clients
written against 2025-11-25 and earlier still open with `initialize`. The Streamable HTTP
transport is one endpoint that accepts POST; a server may answer every request with a single
`application/json` body.

## Approach

The server runs inside the Godot UI process, on the main thread, as a child node of the
`Assistant` autoload (the same arrangement as the OpenRouter `client`). It listens with
Godot's `TCPServer` on `127.0.0.1`, speaks just enough HTTP/1.1 to serve one endpoint
(`POST /mcp`), and hands each JSON-RPC request to a protocol object that calls the same
`ToolRegistry` the built-in assistant uses. Tools need the data models, the command history
and the editor, which only exist in this process, so there is nothing to bridge.

It is split in three layers so that the two that hold the logic can be tested without a
socket (REQ-018 forbids sockets in tests):

1. `McpHttp` — pure functions: bytes in, a parsed request (or "need more" / an HTTP error)
   out; a status, headers and body in, bytes out.
2. `McpProtocol` — JSON-RPC and MCP: takes the parsed JSON body and the HTTP headers,
   returns `{status, body}`. Awaits tool execution.
3. `McpServer` — the node: owns the `TCPServer` and the open peers, polls in `_process`,
   reacts to settings, publishes status. The only layer that touches the network.

**Both protocol eras on one endpoint.** A request whose `params._meta` carries
`io.modelcontextprotocol/protocolVersion` is served under 2026-07-28 rules (header checks,
`resultType`, `ttlMs`/`cacheScope` on cacheable results, `server/discover`). A request
without it is served under legacy rules: `initialize` is answered with the client's version
if it is one of `2025-11-25`, `2025-06-18`, `2025-03-26` (otherwise `2025-11-25`), and
`notifications/initialized` gets `202`. The server issues no session id in either era (it is
optional in the legacy transport), so it holds no per-client protocol state and the two
paths differ only in validation and result decoration. The cost is one extra method and a
branch; the gain is that a client that has not moved to the stateless revision still works.

**Every response is plain JSON, and every connection is closed after its response**
(`Connection: close`). The specification allows a JSON body for any request, and Sonara has
nothing to stream. Closing avoids keep-alive and pipelining edge cases in a hand-written
HTTP layer; a new localhost connection per tool call costs a frame or two.

**The overview is a tool, not an MCP resource.** REQ-008 is met by one MCP-only tool,
`get_project_context`. Clients reliably let the model call tools; many do not put resources
in front of the model without the user attaching them by hand.

**Guidance is the template's first section.** The connection instructions (REQ-007) are the
user's prompt template up to its `# Project` heading, with `{user_instructions}` expanded,
other variables blanked, and a two-line MCP preface in front. The overview tool renders the
part from `# Project` on, then appends the selection. If a user-edited template has no
`# Project` heading, the whole template is the guidance and the shipped template supplies
the project part. Edits to the prompt therefore reach both the built-in assistant and MCP
clients.

**One gate for all tool execution.** A small async lock, `ToolGate`, is held by the built-in
assistant around each tool batch and by the MCP server around each call. That gives REQ-010
and keeps two callers out of the same undo macro.

Rejected:

- *A separate bridge process (stdio or HTTP) relaying to the UI.* It would need a second
  protocol between bridge and UI, a new binary in the release, and it would still execute
  tools in the UI. Only clients without HTTP support would gain.
- *A new autoload.* The server needs `Assistant.registry`, `prompt_context` and the gate; a
  child of `Assistant` gets them without ordering concerns and without growing the autoload
  list.
- *Serving from a thread.* The tools touch scene-tree objects and the command history, so
  work would have to be marshalled back to the main thread anyway. Per-frame polling of a
  handful of sockets is cheap.
- *Modern era only.* Simpler, but a legacy client fails with no way forward (the
  specification's compatibility matrix: "Legacy client, Modern server: fails").

## Thread and ownership

Everything is on the Godot main thread. The engine is not involved.

| State | Owner thread | Reached from | Real-time safe |
|---|---|---|---|
| `TCPServer`, open peers and their read buffers (`McpServer`) | Godot main | `McpServer._process` only | n/a (not on the audio path) |
| `ToolGate` (held flag, waiters) | Godot main | `Assistant._run_turn`, `McpProtocol` | n/a |
| Last client name / last request time / last error (`McpServer`) | Godot main | read by `McpSettingControl` and `AssistantPanel` through signals | n/a |

Tool calls run where they run today; `analyze` awaits `RenderService` and yields frames, so
the UI stays live while the HTTP response is pending (REQ-011).

## Data and protocol changes

No OSC messages. No project-file change.

### Settings (`config.json`, additive)

| Key | Type | Default | Notes |
|---|---|---|---|
| `ai/mcp/enabled` | BOOL | `false` | sub-category "MCP Server"; custom control `McpSettingControl.tscn` (checkbox, status line, address, copy buttons) |
| `ai/mcp/port` | INT | `7010` | range 1024–65535 |

### HTTP surface

- Listens on `127.0.0.1:<port>` only. Endpoint path `/mcp`.
- `POST /mcp` with a JSON body → handled. Any other path → `404`. `GET`, `DELETE` and other
  methods on `/mcp` → `405` with `Allow: POST` (the legacy transport permits `405` for the
  optional GET stream). No CORS headers are ever sent.
- Refused before the body is looked at, with `403`: an `Origin` header whose host is not
  `localhost`, `127.0.0.1` or `[::1]`; a `Host` header whose host is not one of those.
- Limits: headers 16 KiB, body 4 MiB (`413`), 16 open connections (further ones are
  closed), 10 s to deliver a complete request (`408`).
- Responses: `200` + `application/json` for a request, `202` and no body for a
  notification, `400` + a JSON-RPC error without `id` for unparseable JSON or a batch array.

### JSON-RPC methods

| Method | Era | Result |
|---|---|---|
| `server/discover` | modern | `supportedVersions: ["2026-07-28"]`, `capabilities: {tools: {}}`, `instructions`, `ttlMs: 60000`, `cacheScope: "private"`, `_meta` serverInfo `{name: "sonara", version: BuildInfo.version()}` |
| `initialize` | legacy | `protocolVersion`, `capabilities: {tools: {}}`, `serverInfo`, `instructions` |
| `notifications/initialized`, any other notification | both | `202` |
| `ping` | both | `{}` |
| `tools/list` | both | `tools: [{name, description, inputSchema, annotations}]`; modern adds `resultType`, `ttlMs: 60000`, `cacheScope: "private"`. No pagination. |
| `tools/call` | both | `content: [{type: "text", text}]`, `isError`; modern adds `resultType: "complete"` |
| anything else | both | JSON-RPC `-32601`; HTTP `404` in the modern era, `200` in the legacy era |

Modern-era validation, each a `400`: `MCP-Protocol-Version` missing or different from the
body's version → `-32020` HeaderMismatch; a version other than `2026-07-28` → `-32022`
UnsupportedProtocolVersion with `data: {supported, requested}`; `Mcp-Method` (and `Mcp-Name`
for `tools/call`) missing or different from the body → `-32020`.

`tools/call` mapping:

- `params.name` not a registered tool, or `params.arguments` present and not an object →
  JSON-RPC `-32602`, nothing runs (REQ-014).
- Otherwise: acquire the gate, `begin_macro("Assistant")`, `await registry.execute(name,
  arguments)`, `end_macro()`, release. `text = AiTool.to_model_content(result)`,
  `isError = not result.ok` (REQ-005, REQ-009, REQ-013).
- The client hanging up mid-call does not cancel the tool; the result is discarded.

Tool entry: `inputSchema` is `get_parameters()`, `description` is `get_description()`,
`annotations` is `{readOnlyHint: tool.is_read_only(), openWorldHint: false}`.

### Wire details fixed during implementation (2026-12-21)

Checked against the 2026-07-28 and 2025-11-25 specifications while building T-007/T-008; where
they differ from the tables above, these win:

- `server/discover` and modern `ping` results carry `resultType: "complete"`.
- `supportedVersions`, and `data.supported` of `-32022`, list all four served versions
  (`2026-07-28`, `2025-11-25`, `2025-06-18`, `2025-03-26`).
- `Mcp-Name` may arrive Base64-encoded (`=?base64?…?=`) and is decoded before comparison; a
  header value with characters outside visible ASCII, space and tab is a `-32020` failure.
- `Mcp-Method` is required on modern notifications as well as requests.
- Legacy era: a request other than `initialize` whose `MCP-Protocol-Version` header names an
  unsupported version gets `400` (`-32022`; `-32020` when the header says `2026-07-28` but the
  body has no `_meta` version). A missing header is accepted.
- Header overflow is `431`.

### Behaviour fixed during implementation (2026-12-21)

- Settings rows write their value as soon as they are edited (`SettingRow._write_value`), not
  when the dialog is applied, so the server starts, stops or restarts on each edit; stepping
  the port restarts it per step, and Cancel restores the previous values.
- Request checks run in the order Origin, Host, path, method: a foreign host gets `403` even
  on an unknown path.
- A client that sends no `clientInfo` shows as "MCP client". Activity is cleared when the
  server stops or restarts.
- A request the HTTP parser rejects outright (`411`, `417`, `431`, `400`) gets that status
  even from a foreign origin, since the parser runs before the Origin and Host checks. No body
  is processed in either case.
- A tool call still running when the server stops finishes and records its activity; the
  panel hides the indicator while stopped and the next start clears it.
- The status line has a fourth state, "Starting…" (enabled, not yet running, no error).

### Read-only tools (REQ-006)

`AiTool.is_read_only()` is added, default `false`. It returns `true` in: `ListProjectTool`,
`ListMarkersTool`, `ListTracksTool`, `ListChannelsTool`, `ListDevicesTool`,
`SearchAssetsTool`, `ListAssetsTool`, `ListAutomationTool`, `GetDeviceTool`,
`ListClipsTool`, `ReadClipTool`, `ReadSectionTool` and the new `ProjectContextTool`.
`AnalyzeTool` stays `false`: it changes nothing in the project but stops playback, which a
client should not do unasked.

### Client activity (REQ-016)

Neither era gives the server a lasting connection to report (the modern one has none by
design, and no session id is issued in the legacy one). `McpServer` records the client name
from `_meta["io.modelcontextprotocol/clientInfo"]` or `initialize`'s `clientInfo`, and the
time of the last request. "Active" means a request in the last five minutes.

## File-by-file change list

| File | Change |
|---|---|
| `Godot/ai/mcp/McpHttp.gd` (new) | `class_name McpHttp`. Static `parse(buffer: PackedByteArray) -> Dictionary` (`{state: "incomplete" \| "ok" \| "error", method, path, headers (lower-cased keys), body, status}`), `response(status, headers, body) -> PackedByteArray`, `is_local_host(value)`, `is_allowed_origin(value)`. |
| `Godot/ai/mcp/McpProtocol.gd` (new) | `class_name McpProtocol`. Holds the registry, the extra tools, the gate and a guide callable. `handle(headers: Dictionary, body_text: String) -> Dictionary` (`{status, body}`), awaited. Era detection, validation, the method table above, `tool_entries()`. Emits `request_handled(method, tool_name, ok, msec, client_name)`. |
| `Godot/ai/mcp/McpServer.gd` (new) | `class_name McpServer extends Node`. `start()`, `stop()`, `is_running()`, `get_url()`, `get_last_error()`, `get_active_client()`; signals `status_changed`, `activity_changed`. Polls the listener and peers in `_process` (processing is off while stopped). Follows `Settings.setting_changed` for `ai/mcp/*`. Never listens when `Utils.is_test_mode()`. Logs each tool call via `Log.make("McpServer")` (REQ-017) and start failures (REQ-015). |
| `Godot/ai/mcp/McpGuide.gd` (new) | `class_name McpGuide`. Static `instructions(context: PromptContext) -> String` and `project_overview(context: PromptContext, editor: Editor) -> String`, built on `PromptTemplate.split`. |
| `Godot/ai/mcp/ProjectContextTool.gd` (new) | `class_name ProjectContextTool extends AiTool`, name `get_project_context`, no arguments, read-only; returns `ok_text(McpGuide.project_overview(…))`. Registered with the MCP server only. |
| `Godot/ai/mcp/McpSettingControl.tscn` / `.gd` (new) | Custom control for `ai/mcp/enabled`: `%Enabled` checkbox, `%Status` label (Off / Running / the failure reason), `%Url` label, `%CopyUrl` and `%CopyConfig` buttons. Laid out in the scene, nodes reached by unique name. |
| `Godot/ai/tools/ToolGate.gd` (new) | `class_name ToolGate extends RefCounted`. `acquire()` (awaitable, first come first served), `release()`, `is_held()`. |
| `Godot/ai/tools/AiTool.gd` | Add `is_read_only() -> bool` (default `false`). |
| `Godot/ai/tools/` — the 12 tools listed above | Override `is_read_only()` to return `true`. |
| `Godot/ai/tools/ToolRegistry.gd` | Add `get_tools() -> Array` (registration order) for the MCP tool list. |
| `Godot/ai/prompt/PromptTemplate.gd` | Add static `split(template: String) -> Dictionary` (`{guide, project}`) at the first `# Project` line, falling back to the shipped template for a missing project part. |
| `Godot/ai/Assistant.gd` | Add `tool_gate: ToolGate` and `mcp: McpServer` (created and added as a child in `_ready`). `_run_turn` acquires the gate before `begin_macro` and releases it after `end_macro`, including on cancel. |
| `Godot/settings/Settings.gd` | Register `ai/mcp/enabled` and `ai/mcp/port` after the `ai/debug/*` block. |
| `Godot/ai/ui/AssistantPanel.tscn` / `.gd` | Add `%McpStatus` to the `Meta` row: hidden unless the server is running; names the active client, tooltip shows the URL and the last tool. Updates from `Assistant.mcp` signals. |
| `Godot/ai/tests/test_mcp_http.gd` (new) | See test plan. |
| `Godot/ai/tests/test_mcp_protocol.gd` (new) | See test plan. |
| `Godot/ai/tests/test_mcp_guide.gd` (new) | See test plan. |
| `Godot/ai/tests/test_tool_gate.gd` (new) | See test plan. |
| `docs/subsystems/godot-ai-assistant.md` | New "MCP server" section; correct the `is_read_only()` line. |
| `docs/adr/0027-in-process-mcp-server.md` (new) | Records: in-process HTTP server, tools shared through `ToolRegistry`, both protocol eras, no token. |
| `AGENTS.md` | One sentence in the Godot UI section and the subsystem table row. |
| `CHANGELOG.md` | Line under `## [Unreleased]` → Added. |

## Migration and compatibility

`config.json` gains two keys with defaults; old files load with the server off. Nothing in
the project file or the chat sidecar changes. The built-in assistant's only behaviour change
is that its tool batch waits for the gate, which is free whenever no MCP call is running.

## Test plan

All Godot tests run headless with `-- --test`; none opens a socket.

- **Godot:** `godot --headless --path Godot -s ai/tests/test_mcp_http.gd -- --test` —
  `McpHttp.parse`: a request split across reads is "incomplete" then "ok"; header names are
  case-insensitive; missing `Content-Length`, oversized headers/body and garbage give the
  right status; `is_allowed_origin` / `is_local_host` accept `localhost`, `127.0.0.1`,
  `[::1]` with and without a port and refuse `evil.example` and `127.0.0.1.evil.example`
  (REQ-003).
- **Godot:** `… -s ai/tests/test_mcp_protocol.gd -- --test` —
  - tool list equals `registry.get_openrouter_tools()` by name, description and schema, plus
    `get_project_context` (REQ-004);
  - the read-only set is exactly the 13 names above (REQ-006);
  - `tools/call` text equals `AiTool.to_model_content(await registry.execute(…))` for a
    success and a failure, with `isError` set on the failure (REQ-005);
  - with no project, `list_tracks` → `isError`, text `Error: No project open` (REQ-013);
  - unparseable JSON, unknown method, unknown tool and non-object arguments each give the
    listed error, with a recording `HistoryUtil.test_recorder` seeing no command (REQ-014);
  - modern era: `server/discover` shape, header mismatch → `-32020`, unknown version →
    `-32022`, `resultType` present; legacy era: `initialize` echoes a supported version and
    falls back to `2025-11-25`, notification → `202`;
  - works with no API key set (REQ-012).
- **Godot:** `… -s ai/tests/test_mcp_guide.gd -- --test` — `PromptTemplate.split` on the
  shipped template and on one without `# Project`; instructions contain the score-text
  section and the user instructions and no `{…}` left over (REQ-007).
- **Godot:** `… -s ai/tests/test_tool_gate.gd -- --test` — two overlapping holders run
  strictly one after the other, in arrival order (REQ-010).
- **Live** (engine and UI running; these make no sound except the `analyze` render, which is
  offline):
  1. Default settings: `curl -s -m 2 http://127.0.0.1:7010/mcp` fails to connect. Enable the
     server, apply: Settings shows Running and the URL (REQ-001, REQ-002, REQ-016).
  2. `curl -s -X POST http://127.0.0.1:7010/mcp -H 'Content-Type: application/json' -H
     'Origin: https://evil.example' -d '{}'` → `403` (REQ-003).
  3. Add the copied configuration to Claude Code; list tools; ask it to create a track and
     write two bars; undo twice in Sonara (REQ-004, REQ-005, REQ-009). The panel indicator
     names the client (REQ-016).
  4. Run `analyze` over 64 bars from the client while scrolling the Arranger (REQ-011).
  5. Start a built-in assistant turn that calls tools while the client is also working; both
     finish with correct results (REQ-010).
  6. Occupy the port (`nc -l 127.0.0.1 7010`), re-enable: Settings shows the reason, the
     project still plays (REQ-015).
  7. Check `~/.local/state/sonara/logs/ui/last.log` for one line per tool call (REQ-017).
  8. Run the MCP Inspector against the URL in both its current and a legacy protocol
     setting.
  9. `Godot/tests/run_all.sh` with `ai/mcp/enabled` forced on in the test config;
     `ss -ltn | grep 7010` stays empty (REQ-018).

## Risks

| Risk | Mitigation |
|---|---|
| A hand-written HTTP layer mishandles a real client's requests (chunked bodies, `Expect: 100-continue`, odd header casing). | `McpHttp` rejects what it does not implement with a clear status (`411` without `Content-Length`, `417` for `Expect`), and live steps 3 and 8 run against two real clients before the spec converges. Chunked request bodies are added only if a real client sends them. |
| The 2026-07-28 revision is five months old; clients may implement its header rules loosely or still be on the legacy handshake. | Both eras are served. Modern header checks follow the specification's MUSTs; if a mainstream client violates one, relax that check through the divergence protocol rather than silently. |
| A client's request timeout is shorter than a long `analyze`. | `analyze` already caps its range (`MAX_BARS`); note the limit in the docs. Progress streaming (an SSE response) is the later fix if it bites. |
| The gate is left held if a tool's coroutine never returns. | Tools already never throw; the gate is released in the same function that acquired it, after the awaited call. `ToolGate` logs a warning when a holder exceeds 120 s. |
| DNS rebinding or a malicious page reaching the port. | `Origin` and `Host` checks, loopback bind, no CORS headers; unit-tested. |
| The user's edited prompt template has no `# Project` heading, so guidance carries stale project text. | Variables other than `user_instructions` are blanked in the guidance; documented in the subsystem doc. |

## Open questions

None. Resolved on 2026-12-21:

- [x] **Default port** is 7010.
- [x] **`analyze` is not marked read-only**, so a client asks before running it.
