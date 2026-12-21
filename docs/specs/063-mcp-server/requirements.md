# MCP Server — Requirements

Sonara exposes its assistant tools over the Model Context Protocol (MCP), so an external MCP
client (Claude Code, Claude Desktop, Cursor, …) can work on the open project instead of the
built-in assistant.

## Problem

The assistant tools (create tracks, write sections, set device parameters, analyze the mix) can
only be reached through the built-in chat, which needs an OpenRouter API key and its own chat
UI. A user who already works in an MCP-capable client, or who has a subscription there rather
than an OpenRouter account, cannot point that client at Sonara. The tools themselves are
independent of the chat loop, so the gap is only the way in.

## Scope

| | |
|---|---|
| Subsystem | Godot |
| Touches real-time audio thread | no |
| Adds or changes an OSC message | no |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | yes — new settings keys in `config.json`; additive, defaults apply, no migration |

Terms: **MCP server** is the part of the Sonara UI that answers MCP clients. **Built-in
assistant** is the existing chat in the right dock. **Assistant tools** are the tools the
built-in assistant can call today (41 of them, from `list_project` to `analyze`).

## Requirements

### REQ-001 — Off by default, opt-in

The MCP server shall accept connections only WHILE the user has enabled it in Settings. It is
disabled on a fresh install.

- **Acceptance:** with default settings, a connection attempt to the documented address is
  refused; after enabling the setting, an MCP client completes its handshake.

### REQ-002 — Applies without restart

WHEN the user enables, disables or reconfigures the MCP server in Settings, the MCP server
shall start, stop or restart within one second, without restarting Sonara and without
interrupting playback.

- **Acceptance:** toggle the setting while the transport is playing; the client connects /
  loses its connection and audio does not glitch.

### REQ-003 — Local machine only

The MCP server shall accept connections from the local machine only, and shall refuse requests
that originate from a web page.

- **Acceptance:** a connection from another host on the network is refused; a request carrying
  a browser origin that is not the local machine is rejected and runs no tool.

### REQ-004 — Same tools as the built-in assistant

The MCP server shall list every assistant tool with the same name, description and argument
schema the built-in assistant sends to its model. A tool added to or removed from the built-in
assistant shall appear in or disappear from the MCP tool list with no further work.

- **Acceptance:** a test compares the MCP tool list with the built-in assistant's tool list:
  same names, descriptions and schemas, none missing, none extra (apart from REQ-008's).
- **Example:** `tools/list` includes `write_section` with `shared_clips` in its schema.

### REQ-005 — Same results as the built-in assistant

WHEN an MCP client calls an assistant tool, the MCP server shall run it against the open
project and return the text the built-in assistant's model would have received. A failed tool
shall be reported as a tool error carrying the same message, not as a protocol error.

- **Acceptance:** a test calls a tool through the MCP server and through the built-in path with
  the same arguments on identical projects and compares the returned text.
- **Example:** `rename_track {track: "Bas", name: "Bass"}` with no such track → tool error
  `No track named 'Bas'. Did you mean: Bass Line?`.

### REQ-006 — Read-only and mutating tools are distinguishable

The MCP server shall mark each tool as read-only or mutating, so a client can auto-approve the
read-only ones.

- **Acceptance:** `list_tracks`, `read_section`, `get_device`, `search_assets` are marked
  read-only; `write_section`, `delete`, `set_mixer` are not. A test pins the full set of
  read-only tools; a tool that is not marked counts as mutating.

### REQ-007 — Usage guidance on connect

The MCP server shall give a client that connects or asks for it the same conventions and tool guidance the
built-in assistant gets (naming, device paths, score text format, when to analyze), including
the user's own instructions from Settings, and without any project state.

- **Acceptance:** the guidance a connected client receives contains the score-text section and
  the user-instructions text; it contains no track or clip names.

### REQ-008 — Project overview and selection on request

The MCP server shall let a client read, at any time, the project overview the built-in
assistant receives with each request (name, tempo, time signature, markers, playhead, range,
tracks, clips, mixer, devices on the focused channel) and the current selection context (the
same items the chat composer shows as badges).

- **Acceptance:** select two clips in the Arranger, request the overview from the client: both
  clips are named under the selection, and the tempo matches the transport bar.

### REQ-009 — Undoable, one step per call

WHEN an MCP client's tool call changes the project, the editor shall record it as one undo
step, labelled as coming from the assistant.

- **Acceptance:** call `create_track` then `write_section` from a client; Ctrl+Z twice restores
  the project to its state before the first call, one call per undo.

### REQ-010 — One tool at a time

The MCP server shall run tool calls one at a time in the order they arrive, including calls
from several connected clients. WHILE the built-in assistant is running a batch of tools, MCP
tool calls shall wait until that batch has finished, and the other way around.

- **Acceptance:** a test fires two mutating calls together; the second starts after the first
  returns, and both results are correct.

### REQ-011 — Slow tools neither freeze the UI nor time out

WHILE a tool call is running (for example `analyze`, which renders for several seconds), the
Sonara UI shall stay responsive and the MCP server shall keep the client's request open until
the result is ready.

- **Acceptance:** call `analyze` over 64 bars from a client; the Arranger can be scrolled
  meanwhile and the client receives the grid.

### REQ-012 — Works without an OpenRouter key

The MCP server shall work with no OpenRouter API key configured.

- **Acceptance:** with the key empty and `OPENROUTER_API_KEY` unset, a client lists tools and
  runs `list_project`.

### REQ-013 — No project open

IF a client calls a tool while no project is open, THEN the MCP server shall return the tool
error `No project open` and stay connected.

- **Acceptance:** close the project, call `list_tracks`; open a project, call it again and get
  the track list on the same connection.

### REQ-014 — Bad requests don't hurt

IF a client sends a malformed request, an unknown method, an unknown tool name or arguments
that are not an object, THEN the MCP server shall answer with a protocol error and shall leave
the project unchanged and the UI running.

- **Acceptance:** a test sends each of the four and checks the error reply and an unchanged
  undo history.

### REQ-015 — Start failures are reported, not fatal

IF the MCP server cannot start (for example its address is already in use), THEN the Settings
page shall show the reason, the rest of Sonara shall work normally, and the failure shall be
written to the UI log.

- **Acceptance:** occupy the configured port, enable the server: Settings shows "port 7010 is
  in use" (or equivalent) and the project still plays.

### REQ-016 — Status and connection details are visible

WHILE the MCP server is enabled, the Settings page shall show whether it is running, the
address a client must be given, and a ready-to-copy client configuration. The UI shall also
show, outside Settings, that an MCP client is active: one has made a request in the last five
minutes. (The current MCP revision has no lasting connection to report; see design.md.)

- **Acceptance:** paste the copied configuration into Claude Code; it connects with no further
  editing, and after its first request the indicator appears and names the client.

### REQ-017 — Tool activity is logged

WHEN an MCP tool call finishes, the MCP server shall write the tool name, whether it succeeded
and how long it took to the UI log. Arguments and results are not logged.

- **Acceptance:** after `set_tempo` from a client, `~/.local/state/sonara/logs/ui/last.log`
  has one line naming `set_tempo` and its outcome.

### REQ-018 — Inert in tests

WHILE Sonara runs in test mode (`-- --test`), the MCP server shall not open any network
socket, whatever the settings say.

- **Acceptance:** `Godot/tests/run_all.sh` runs three scripts in parallel with the setting
  forced on and none of them binds a port.

## Non-functional

- **Latency / performance:** a disabled server costs nothing per frame. An enabled, idle server
  adds no measurable frame time. Tool calls run on the UI's main thread like the built-in
  assistant's, so their cost is unchanged.
- **Compatibility:** the built-in assistant behaves exactly as before, with the server on or
  off. Old `config.json` files load with the server disabled.
- **Security:** no secret (OpenRouter key, file contents outside the asset library) is
  reachable through the MCP server that is not reachable through the assistant tools today.

## Out of scope

- The built-in assistant acting as an MCP *client* (using other servers' tools).
- Access from another machine, TLS, or user accounts.
- New tools that the built-in assistant doesn't have (transport control, open/save project,
  export). They can be added later and will show up on both sides (REQ-004).
- Returning audio or images to the client; `analyze` stays text.
- Showing an external client's conversation in the Assistant panel, or saving it with the
  project.
- MCP features beyond tools and connection guidance (prompts, sampling, elicitation).
- Running Sonara headless as a pure MCP server.

## Open questions

None. Resolved on 2026-12-21:

- [x] **Direction.** Sonara is the MCP server; outside clients drive it.
- [x] **How clients connect.** HTTP on a localhost port served by the running UI. No launcher
  program.
- [x] **Access token.** None; REQ-003 covers the browser case.
- [x] **Both at once.** The built-in assistant and MCP clients may work on the same project,
  taking turns (REQ-010).
- [x] **Activity display.** An indicator in the Assistant panel plus the log (REQ-017); no
  list of MCP calls in the panel.
