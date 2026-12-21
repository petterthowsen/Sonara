# MCP Server — Tasks

Implements [design.md](./design.md).

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

Test command form: `godot --headless --path Godot -s ai/tests/<script>.gd -- --test`. No test
opens a socket. Run Godot test scripts one at a time (`Godot/tests/run_all.sh -j1 mcp
tool_gate`), not in parallel with a cargo build.

## Phase 1 — foundations (no network, no behaviour change)

- [x] **T-001** [REQ-006] Add `AiTool.is_read_only()` and mark the read-only tools.
  - _Files_: `Godot/ai/tools/AiTool.gd`, `ListProjectTool.gd`, `ListMarkersTool.gd`,
    `ListTracksTool.gd`, `ListChannelsTool.gd`, `ListDevicesTool.gd`, `SearchAssetsTool.gd`,
    `ListAssetsTool.gd`, `ListAutomationTool.gd`, `GetDeviceTool.gd`, `ListClipsTool.gd`,
    `ReadClipTool.gd`, `ReadSectionTool.gd` (all in `Godot/ai/tools/`)
  - _Output_: default `false`; the 12 tools return `true`; `AnalyzeTool` untouched
  - _Verify_: `Godot/tests/run_all.sh -j1 ai/tests` still passes (pinned set is tested in T-007)
  - _Depends on_: —

- [x] **T-002** [REQ-004] Add `ToolRegistry.get_tools()`.
  - _Files_: `Godot/ai/tools/ToolRegistry.gd`
  - _Output_: tools in registration order
  - _Verify_: covered by T-007's tool-list comparison
  - _Depends on_: —

- [x] **T-003** [REQ-010] `ToolGate`: awaitable first-come-first-served lock.
  - _Files_: `Godot/ai/tools/ToolGate.gd`, `Godot/ai/tests/test_tool_gate.gd`
  - _Output_: `acquire()`, `release()`, `is_held()`; a warning when held longer than 120 s
  - _Verify_: `test_tool_gate.gd` — two overlapping holders run one after the other in arrival
    order; a third queued behind them runs last
  - _Depends on_: —

- [x] **T-004** [REQ-010] The built-in assistant holds the gate around each tool batch.
  - _Files_: `Godot/ai/Assistant.gd`
  - _Output_: `tool_gate` member; `_run_turn` acquires before `begin_macro` and releases after
    `end_macro`, on the cancel path too
  - _Verify_: `Godot/tests/run_all.sh -j1 ai/tests` passes; read the diff to confirm every exit
    from the batch releases
  - _Depends on_: T-003

- [x] **T-005** [REQ-007, REQ-008] `PromptTemplate.split`, `McpGuide`, `ProjectContextTool`.
  - _Files_: `Godot/ai/prompt/PromptTemplate.gd`, `Godot/ai/mcp/McpGuide.gd`,
    `Godot/ai/mcp/ProjectContextTool.gd`, `Godot/ai/tests/test_mcp_guide.gd`
  - _Output_: `split()` → `{guide, project}`; `McpGuide.instructions()` (MCP preface, guide
    part, user instructions expanded, other variables blanked); `project_overview()` (project
    part rendered plus `SelectionContext` lines); tool `get_project_context`, read-only
  - _Verify_: `test_mcp_guide.gd` — split of the shipped template and of one without
    `# Project`; instructions contain the score-text section and a user-instructions string,
    contain no `{`…`}` token and no track name from a test project
  - _Depends on_: T-001

## Phase 2 — protocol and HTTP (still no socket)

- [x] **T-006** [REQ-003, REQ-014] `McpHttp`: request parsing and response writing.
  - _Files_: `Godot/ai/mcp/McpHttp.gd`, `Godot/ai/tests/test_mcp_http.gd`
  - _Output_: `parse`, `response`, `is_local_host`, `is_allowed_origin`; limits 16 KiB headers,
    4 MiB body; `411` without `Content-Length`, `417` for `Expect`
  - _Verify_: `test_mcp_http.gd` — split request is "incomplete" then "ok"; header-name case;
    each limit and its status; origin/host accept `localhost`, `127.0.0.1`, `[::1]` with and
    without port and refuse `evil.example` and `127.0.0.1.evil.example`
  - _Depends on_: —

- [x] **T-007** [REQ-004, REQ-005, REQ-006, REQ-009, REQ-012, REQ-013, REQ-014] `McpProtocol`:
  tool listing and tool calls, legacy era.
  - _Files_: `Godot/ai/mcp/McpProtocol.gd`, `Godot/ai/tests/test_mcp_protocol.gd`
  - _Output_: `handle(headers, body_text)` → `{status, body}`; `initialize`,
    `notifications/*`, `ping`, `tools/list`, `tools/call` (gate + `begin_macro("Assistant")` /
    `end_macro`); `request_handled` signal; errors `-32700`, `-32600`, `-32601`, `-32602`
  - _Verify_: `test_mcp_protocol.gd` — tool list equals `get_openrouter_tools()` plus
    `get_project_context`; read-only set is exactly the 13 names; call text equals
    `AiTool.to_model_content` for a success and a failure; `Error: No project open` with
    `isError`; the four bad requests give their errors and `HistoryUtil.test_recorder` records
    nothing; `initialize` version echo and fallback; passes with no API key
  - _Depends on_: T-001, T-002, T-003, T-005

- [x] **T-008** [REQ-005, REQ-007, REQ-014] `McpProtocol`: 2026-07-28 era.
  - _Files_: `Godot/ai/mcp/McpProtocol.gd`, `Godot/ai/tests/test_mcp_protocol.gd`
  - _Output_: era detection from `params._meta`; `server/discover`; `resultType`, `ttlMs`,
    `cacheScope`; header validation (`-32020`), version check (`-32022` with `data`); `404`
    for an unknown method; client name from `clientInfo`
  - _Verify_: `test_mcp_protocol.gd` — discover shape incl. instructions; each validation
    failure; a modern `tools/call` carries `resultType: "complete"`; before writing the
    asserts, re-read the transport and schema pages (Context7
    `/websites/modelcontextprotocol_io_specification_2026-07-28`) and match field names
  - _Depends on_: T-007

## Phase 3 — the server

- [x] **T-009** [REQ-001, REQ-002] Register the settings.
  - _Files_: `Godot/settings/Settings.gd`
  - _Output_: `ai/mcp/enabled` (BOOL, false) and `ai/mcp/port` (INT, 7010, 1024–65535) under
    AI → "MCP Server"
  - _Verify_: `Godot/tests/run_all.sh -j1 settings_registry` passes; both rows show in Settings → AI
  - _Depends on_: —

- [x?] **T-010** [REQ-001, REQ-002, REQ-003, REQ-011, REQ-015, REQ-017, REQ-018] `McpServer`
  node, created by `Assistant`.
  - _Files_: `Godot/ai/mcp/McpServer.gd`, `Godot/ai/Assistant.gd`
  - _Output_: listens on `127.0.0.1`; per-frame polling only while running; origin/host
    check before the body; 16-connection and 10 s limits; `Connection: close`; follows
    `Settings.setting_changed`; `status_changed` / `activity_changed`; one log line per tool
    call (name, outcome, ms — no arguments); start failure kept in `get_last_error()` and
    logged; never listens in test mode
  - _Verify_: live — with the server enabled,
    `curl -s -X POST http://127.0.0.1:7010/mcp -H 'Content-Type: application/json' -d
    '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'` returns 42 tools; the same with
    `-H 'Origin: https://evil.example'` returns `403`; disabling the setting makes curl fail
    to connect. Tests: `Godot/tests/run_all.sh -j1 ai/tests` with `ai/mcp/enabled` forced on
    in the test config while `ss -ltn | grep 7010` stays empty
  - _Depends on_: T-004, T-006, T-008, T-009

## Phase 4 — UI

- [x?] **T-011** [REQ-015, REQ-016] Settings control with status and copy buttons.
  - _Files_: `Godot/ai/mcp/McpSettingControl.tscn`, `Godot/ai/mcp/McpSettingControl.gd`,
    `Godot/settings/Settings.gd` (`.scene(...)` on `ai/mcp/enabled`)
  - _Output_: a scene (nodes by `%UniqueName`): checkbox, status line (Off / Running / the
    failure reason), URL, Copy URL, Copy Config (the JSON `mcpServers` entry). Check the
    current Claude Code HTTP server configuration format before fixing the copied text
  - _Verify_: live — status follows enable/disable; with `nc -l 127.0.0.1 7010` running it
    shows the port-in-use reason and the project still plays; the copied config connects
    Claude Code unedited
  - _Depends on_: T-010

- [x?] **T-012** [REQ-016] Activity indicator in the Assistant panel.
  - _Files_: `Godot/ai/ui/AssistantPanel.tscn`, `Godot/ai/ui/AssistantPanel.gd`
  - _Output_: `%McpStatus` in the `Meta` row; hidden while the server is off; names the
    client after a request and clears five minutes after the last one; tooltip with URL and
    last tool
  - _Verify_: live — make one request from a client: the name appears; `Godot/tests/run_all.sh -j1
    dock_layout theme_usage` (both load the panel) still pass
  - _Depends on_: T-010

## Phase 5 — docs

- [x] **T-013** [REQ-all] Subsystem doc, ADR, AGENTS.md, changelog.
  - _Files_: `docs/subsystems/godot-ai-assistant.md`,
    `docs/adr/0027-in-process-mcp-server.md`, `AGENTS.md`, `CHANGELOG.md`
  - _Output_: "MCP server" section (layers, eras, gate, settings, how to connect a client,
    the `# Project` heading rule, `analyze` duration note); the `is_read_only()` line now
    true; ADR recording in-process HTTP, shared registry, both eras, no token; AGENTS.md
    sentence and subsystem-table row; changelog line under Added
  - _Verify_: every file and symbol named in the new section exists (`grep`); the changelog
    line names Settings → AI → MCP Server
  - _Depends on_: T-012

## Phase 6 — live verification

- [ ] **T-014** [REQ-all] Run design.md's live steps 1–9 with the engine and UI running.
  - _Files_: —
  - _Output_: each step's result noted in `STATUS.md`; the tracking issue commented
  - _Verify_: steps 1–9 of design.md "Test plan → Live", in particular: Claude Code creates
    a track and writes two bars, two undos restore the project (REQ-009); `analyze` over 64
    bars returns while the Arranger scrolls (REQ-011); a built-in turn and a client working
    at once both finish correctly (REQ-010); MCP Inspector works in the current and a legacy
    protocol setting. Ask before starting an engine: one may already hold port 7000
  - _Depends on_: T-013

  - _Progress 2026-12-21_: a Claude Code session connected to the running app and called all
    42 tools, each succeeding at least once; edits read back correctly and `analyze` returned
    (live step 3 in part, step 4 without the scrolling check). Not yet run: steps 1, 2, 5–9,
    and the two-undo check of step 3. The tool and editor defects that session found are
    outside this spec and tracked separately.

- [ ] **T-015** [REQ-all] Converge.
  - _Files_: `docs/specs/063-mcp-server/tasks.md`
  - _Output_: `git diff master` compared with requirements and tasks; gaps appended as new
    tasks, or "converged" reported
  - _Verify_: every REQ id has a task marked `[x]`
  - _Depends on_: T-014
