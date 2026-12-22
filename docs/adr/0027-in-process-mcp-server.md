# 0027 — The MCP server runs inside the UI process

Status: accepted (spec 063, `docs/specs/063-mcp-server/`).

## Context

Users want to drive Sonara from an MCP client such as Claude Code or Claude Desktop instead of the
built-in assistant, with no OpenRouter key. The assistant's tools (`Godot/ai/tools/`) need the data
models, the command history and the editor, and those exist only in the Godot UI process. MCP has
two protocol eras in use: the stateless 2026-07-28 revision (version in `params._meta`,
`server/discover`, header checks) and the older `initialize` handshake (2025-11-25 and earlier),
which many clients still send.

## Decision

- **An HTTP server inside the Godot UI, on the main thread.** `McpServer` (`Godot/ai/mcp/`) is a
  child node of the `Assistant` autoload, like the OpenRouter `client`. It listens with `TCPServer`
  on `127.0.0.1` (default port 7010, `ai/mcp/port`), polls its sockets in `_process`, and serves
  one endpoint, `POST /mcp`, with plain JSON responses and `Connection: close`. It is off by default
  (`ai/mcp/enabled`). The HTTP handling is split into pure `McpHttp` (bytes) and `McpProtocol`
  (JSON-RPC) so tests run without sockets, and the server never listens in test mode.
- **Tools are shared, not duplicated.** `McpProtocol` lists and calls the same `ToolRegistry` the
  built-in assistant uses (`Assistant.registry`), and returns `AiTool.to_model_content()` text, so a
  client sees the same names, schemas and results. A new tool in `ToolRegistry.create_default()`
  reaches both. The only MCP-only tool is `get_project_context`, which carries the overview the
  built-in assistant gets in its system prompt. A `ToolGate` shared with `Assistant._run_turn` runs
  one tool batch or MCP call at a time, each in one "Assistant" undo macro.
- **Both protocol eras on one endpoint.** A request with `io.modelcontextprotocol/protocolVersion`
  in `params._meta` gets 2026-07-28 rules; one without gets legacy rules, including `initialize`.
  No session id is issued in either era, so the server keeps no per-client protocol state and the
  two paths differ only in validation and result fields.
- **No access token.** The socket binds to loopback only, and a request whose `Origin` or `Host`
  is not `localhost`, `127.0.0.1` or `[::1]` gets `403` before its body is read. No CORS headers
  are sent. This is the same trust level as the engine's OSC port, which also binds to
  `127.0.0.1` and has no authentication: any local process can already control Sonara.

## Rejected

- **A separate bridge process (stdio or HTTP) relaying to the UI.** It would need a second
  protocol between bridge and UI and a new binary in the release, and tools would still run in the
  UI. Only clients without HTTP support would gain.
- **Serving from a worker thread.** The tools touch scene-tree objects and the command history, so
  every call would be marshalled back to the main thread anyway. Polling a few sockets per frame
  is cheap.
- **A new autoload.** The server needs the assistant's registry, prompt context and gate; as a
  child of `Assistant` it gets them without autoload ordering concerns.
- **Only the 2026-07-28 revision.** Simpler, but a client still on the `initialize` handshake
  would fail with no way forward.

## Consequences

- Sonara has a hand-written HTTP/1.1 layer. It supports only what MCP clients need: no chunked
  request bodies (`411`), no `Expect: 100-continue` (`417`), no keep-alive or pipelining. A client
  that needs one of these will fail until it is added.
- A request is read and answered from `_process`, so each one waits up to a frame or two, and
  longer while the UI is stalled.
- Responses are single JSON bodies: no streaming and no progress notifications. A long `analyze`
  holds the request open until it finishes, so a client's request timeout must allow several
  seconds.
  (Amended below.)
- MCP calls and built-in assistant batches wait for each other through the gate.
- Any local process or user can use the server while it is enabled. Turning it on is the user's
  choice.

## Amendment 2026-12-21 — progress and cancel (spec 064)

A long `analyze` outlived clients' request timeouts, and the render carried on with retries queued
behind it. Two statements above no longer hold:

- **Responses can be event streams.** When a client asks for progress (`_meta.progressToken`) and
  accepts `text/event-stream`, and the tool reports progress, the response is a stream of
  `notifications/progress` events ending with the reply. Every other call still gets a single JSON
  body. Rejected: a stream for every call, which changes working behaviour for no gain.
- **A client that gives up cancels its call**, by closing the connection or with
  `notifications/cancelled`. A call still waiting for the gate then never runs, and a running
  `analyze` stops. Any other tool that has started finishes, so no edit is left half done. The
  2025-11-25 revision says a disconnect should not mean cancel, but that is for resumable streams;
  here nobody could receive the result.

A client that ignores progress can still time out on a long render; `pre_roll_bars` shortens it.
