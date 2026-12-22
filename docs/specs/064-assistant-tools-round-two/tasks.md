# Assistant Tools, Round Two — Tasks

Implements [design.md](./design.md). Parts are built one after another.

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

## Part A — automation

- [x] **T-001** [REQ-001, 002, 003] `write_automation`, with `list_automation` positions following the
  time signature map. Register it, add the prompt bullet.
  - _Files_: `Godot/ai/tools/WriteAutomationTool.gd` (new), `AutomationToolUtil.gd`, `ToolRegistry.gd`,
    `Godot/history/AutomationActions.gd`, `Godot/ai/prompt/system_prompt.md`,
    `Godot/ai/tests/test_write_automation.gd` (new)
  - _Verify_: `Godot/tests/run_all.sh automation ai/tests`
  - _Depends on_: —

## Part B — analysis

- [x] **T-002** [REQ-004] `pre_roll_bars` on `analyze`, with the caveat line and prompt text.
  - _Files_: `AnalyzeTool.gd`, `system_prompt.md`, `test_analyze_tool.gd`
  - _Verify_: `Godot/tests/run_all.sh analyze`
  - _Depends on_: T-001
- [x] **T-003** [REQ-005] `ToolCall`, passed through `ToolRegistry` and used by `AnalyzeTool` and the
  built-in assistant's Stop.
  - _Files_: `ToolCall.gd` (new), `AiTool.gd`, `ToolRegistry.gd`, `AnalyzeTool.gd`, `Godot/ai/Assistant.gd`
  - _Verify_: `Godot/tests/run_all.sh analyze render_service`
  - _Depends on_: T-002
- [x] **T-004** [REQ-005, 006] MCP cancel: disconnect, `notifications/cancelled`, server stop, queued calls.
  - _Files_: `McpProtocol.gd`, `McpServer.gd`, their tests
  - _Verify_: `Godot/tests/run_all.sh mcp tool_gate`
  - _Depends on_: T-003
- [x] **T-005** [REQ-007] MCP progress over an SSE response.
  - _Files_: `McpHttp.gd`, `McpProtocol.gd`, `McpServer.gd`, their tests
  - _Verify_: `Godot/tests/run_all.sh mcp`
  - _Depends on_: T-004

## Part C — project file

- [x] **T-006** [REQ-011] Tool edits set the unsaved flag.
  - _Files_: `Godot/editor/Editor.gd`, `Godot/history/CommandHistory.gd`, `test_project_file_tools.gd` (new)
  - _Verify_: the new test fails without the fix; `Godot/tests/run_all.sh history quit editor project_file`
  - _Depends on_: T-005
- [x] **T-007** [REQ-008, 009, 010] File and saved state in the overview, prompt and `list_project`;
  `save_project_as`.
  - _Files_: `ProjectFileInfo.gd` (new), `SaveProjectAsTool.gd` (new), `ListProjectTool.gd`,
    `ToolRegistry.gd`, `PromptContext.gd`, `McpGuide.gd`, `system_prompt.md`, tests
  - _Verify_: `Godot/tests/run_all.sh project_file mcp prompt`
  - _Depends on_: T-006

## Part D — transport and mixer

- [x] **T-008** [REQ-012, 013] `transport` tool and `changes` on `set_mixer`, with prompt text.
  - _Files_: `TransportTool.gd` (new), `SetMixerTool.gd`, `ToolRegistry.gd`, `system_prompt.md`, tests
  - _Verify_: `Godot/tests/run_all.sh transport_tool set_mixer`
  - _Depends on_: T-007

## Docs (each part updates its own)

- [x] **T-009** `docs/subsystems/godot-ai-assistant.md`, `docs/adr/0027-in-process-mcp-server.md`
  (progress, cancel), `CHANGELOG.md` under Unreleased.
  - _Verify_: no doc still says that there is no progress or that a hang-up doesn't cancel (spec 063
    excepted)
  - _Depends on_: T-008

## Live verification

- [x] **T-010** [REQ-all] With Sonara and an MCP client:
  1. Ask for a volume fade over four bars. Play it; one Ctrl+Z removes it.
  2. In a long project, `analyze` the last bars with and without `pre_roll_bars: 8`. The first
     shows progress or at least doesn't time out where it used to.
  3. Start a long `analyze` and interrupt the client. A new `analyze` starts at once.
  4. Do the same from the built-in assistant with Stop.
  5. Start from the startup template and ask what file is open; ask for a Save As; check the title,
     File > Open Recent and that a second Save As to the same name is refused.
  6. In a saved project, make one tool edit and quit: Sonara asks about unsaved changes.
  7. "Play from bar 21", "stop"; rebalance four channels in one call, then one Ctrl+Z.
  - _Depends on_: T-009
