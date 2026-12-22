# Assistant Tools, Round Two — Design

Implements [requirements.md](./requirements.md). Four parts, built in this order: A automation,
B analysis, C project file, D transport and mixer.

Tool conventions are in `docs/ai-tracks-and-automation-plan.md` ("Read first") and
`docs/subsystems/godot-ai-assistant.md`: names not ids, validate everything before changing
anything, one undo step per call, real units, `ok_text(summary, data)`.

## A. `write_automation` (REQ-001–003)

Build Phase 2 of `docs/ai-tracks-and-automation-plan.md` (arguments, execution, prompt examples and
tests are there) with these corrections, which win over the plan and #101:

- **Positions** go through `AiTool.resolve_song_position`, not `resolve_start_ticks`. The latter
  counts bars in the base time signature and reads unparseable text as the playhead or tick 0. So
  a position is a bar number or `"bar.beat.tick"`; raw ticks are not accepted.
- **Reading must match:** `AutomationToolUtil._bbt` formats with the base time signature. Switch it
  to `ScoreSection.where` so listed positions can be written back.
- **String values:** `list_automation` prints values with `AutomationTarget.format_value` (e.g.
  `-6.0 dB`). `to_normalized` accepts those strings as well as bare numbers; see
  `AutomationTarget.parse_edit_text`. Volume at the bottom of its range must round-trip too.
  That text alone doesn't round-trip (it rounds, CC prints 0–1, and a parameter with a
  `display_curve` prints numbers in another scale), so listing goes through
  `AutomationToolUtil.format_value`: the control's text when it reads back to the same point, else
  the plain number `to_normalized` takes. CC is listed as 0–127. Text with a unit is refused for
  `display_curve` parameters. Holds are listed with the third element `"step"`.
- **Range checks:** dB values clamp to -60..12 as in `SetMixerTool`. Pan outside -1..1 and CC
  outside 0..127 are errors.
- **`clear`** is `{start, end}`, both song positions, `end` exclusive as in the other tools. The
  default range is the first to the last point, both included. A written point also replaces one on its
  own tick when it lies outside `clear`.
- **Limits:** a bent ramp (`tension`) is not listed and becomes straight when written back; of two
  points on the same tick only the last is written; stage and modulator lanes can be listed, not
  written.

`AutomationActions.create_lane_commands` already builds the lane-create command; build the remove
and add commands beside it.

## B. Analysis (REQ-004–007)

### Pre-roll

`AnalyzeTool` gets an optional integer `pre_roll_bars` (≥ 0). `plan_request` counts bars back from
the bar containing `start` through `project.time_signature_map` and sets `pre_roll_ticks`
(0 bars = exactly `start`). If it reaches bar 1, use -1 (from the start) and add no caveat.
Otherwise the result text starts with one line naming the bar rendering began at and saying that
notes held since before it are missing. The description recommends 4–8 bars for ranges late in a
song, and leaving it out for sustained material. The default stays "from the start": a wrong
reading is worse than a slow one.

### `ToolCall`: progress and cancel for a running tool

New `Godot/ai/tools/ToolCall.gd`, `class_name ToolCall extends RefCounted`:

- `signal cancelled`, `cancel()` (idempotent), `is_cancelled() -> bool`
- `signal progressed(fraction: float, message: String)`, `report_progress(fraction, message)`

`ToolRegistry.execute(name, args, call: ToolCall = null)` puts it in `AiTool.tool_call` for the
duration of the call (not `call`, which GDScript confuses with `Object.call()`) and clears it afterwards. A field is safe because `ToolGate` allows one tool at a time,
and it leaves the `execute(args)` signature of about 50 tools alone. Tools must accept null.

`AnalyzeTool` is the only tool that uses it: it reports progress from `RenderService.progress_changed`
(starting with 0), and on `cancelled` calls `RenderService.cancel()`, but only while the running job
is its own (`current_job_id`). It then waits for the engine's `cancelled` answer as usual and
returns `fail("Analysis cancelled")`. Already cancelled on entry: fail without sending anything.
Disconnect every signal when done.

`Assistant` creates a `ToolCall` per tool call in `_run_turn`; `Assistant.cancel()` cancels it.

### MCP

`McpProtocol.handle(headers, body_text, call: ToolCall = null, send: Callable = Callable())`:

- Keeps the `tools/call` requests in flight (JSON-RPC id and `ToolCall`), from arrival to reply.
- `_run_tool` checks `call.is_cancelled()` **after** `gate.acquire()`; if cancelled it releases the
  gate and returns a failure without running the tool (REQ-006, for every tool). A tool already
  running is not interrupted unless it listens to `cancelled`.
- `notifications/cancelled` with `params.requestId` cancels the matching call. Legacy clients rely
  on this: on a timeout they send it and may leave the connection open. There is no session, so ids
  from two clients can collide: if more than one call in flight has the id, ignore it. Compare ids
  after `_clean_id`, keeping strings and numbers distinct. Always answer `202`.
- Progress is on when `params._meta.progressToken` is a string or number, `Accept` lists
  `text/event-stream`, and `send` is valid. Each `progressed` then becomes a
  `notifications/progress` message (`progressToken` with its original type, `progress`, `total: 1`,
  `message`) passed to `send`. Values must strictly increase; send at most about two per second.

`McpHttp` gets two pure functions: the head of a `text/event-stream` response (`200`,
`Cache-Control: no-cache`, `Connection: close`, no `Content-Length`), and one SSE event for a JSON
string.

`McpServer`:

- Creates a `ToolCall` per connection and passes it with a `send` that belongs to that connection.
- The first message sent switches the connection to streaming: head, then events. The final reply
  goes out as the last event and the connection closes. Without any progress the reply is plain
  JSON, so every short tool behaves as today.
- A streaming connection writes while its request is still being handled; keep partial writes and
  their order correct.
- A disconnect while handling cancels the `ToolCall`, in both eras. 2026-07-28 requires it. The
  legacy revision says a disconnect SHOULD NOT mean cancel, but that is for resumable streams; here
  nobody could ever receive the result. Stopping the server cancels its calls as well.

This replaces two statements of spec 063 ("every response is plain JSON", "hanging up does not
cancel the tool"). ADR 0027 and the subsystem doc are updated to match; spec 063 itself stays as a
record.

Check the wire details against the specification through Context7
(`/websites/modelcontextprotocol_io_specification_2026-07-28` and
`…_specification_2025-11-25`).

Rejected: an SSE stream for every call (no gain, and it changes working behaviour for all tools);
a cancel tool (the client has already given up by then).

## C. Project file (REQ-008–011)

- **Unsaved flag.** Inside a macro, `Editor.execute_command` calls `_sync_modified_from_history`
  before the macro is on the undo stack, and nothing calls it after `CommandHistory.end_macro()`.
  Connect `CommandHistory.history_changed` to `_sync_modified_from_history` in `Editor`. Check that
  opening, closing and saving a project still end with `is_modified == false`, and that changes made
  without history (`_mark_modified` in `set_tempo` and `set_time_signature`, if they still exist
  as such) aren't lost.
  An open macro that already holds commands counts as unsaved too, so quitting while the assistant
  is still working asks. A save made while it holds commands sets no save point
  (`CommandHistory.mark_save_point`): the macro lands as one later step that includes saved edits,
  so no undo depth matches the file.
- **Save during a project switch.** `Editor.save_project` waits for plugin states before it writes.
  If another project was opened meanwhile it now returns false instead of writing that project to
  the first one's path.
- **State.** New static helper `Godot/ai/tools/ProjectFileInfo.gd` returns the path, the unsaved
  flag, the kind (new, startup template, saved file) and one line of text for the model. A startup
  template project is a *new* project as far as the user is concerned: `Editor.save_project` already
  refuses to write the template, so say that edits don't touch it.
- **Name.** `project_name` stays "Untitled" after a save, because nothing updates it. For a saved
  file, show the file's base name in the prompt and in `list_project`. The stored field is unchanged.
- **Prompt.** New variable `{project_file}` in `PromptContext` and a `- File: {project_file}` line in
  `system_prompt.md` under `## Current project:`. A user-edited template won't have it, so
  `McpGuide.project_overview` adds the line itself when the template's project part doesn't
  reference the variable. `ListProjectTool` adds the same facts.
- **Tool.** `Godot/ai/tools/SaveProjectAsTool.gd`, name `save_project_as`, one required argument
  `name`. A trailing `.sonara` is dropped. Refuse an empty name, one starting with a dot, and any
  name that `validate_filename()` would change. The target is `Sonara.get_projects_dir()` (with an
  override for tests), created if missing. Refuse an existing file and suggest another name.
  Then `await Sonara.editor.save_project(path)` and report the full path; check the return value.
  The description says it is not undoable, that Sonara continues in the new file, and that the old
  file keeps its last saved content.
- Known limit: when the built-in assistant edits and saves in one batch, the batch lands on the undo
  stack after the save, so the project shows as unsaved. That errs on the safe side.

## D. Transport and mixer (REQ-012, REQ-013)

- `Godot/ai/tools/TransportTool.gd`, name `transport`: `action` (`play`, `stop`, `locate`), and
  `start` (song position via `resolve_song_position`; required for `locate`, optional for `play`,
  refused for `stop`). It uses `Editor.set_playhead`, `play` and `pause`; `stop` leaves the playhead
  where it is. Refuse while `Editor.is_rendering()`, because those methods return silently then.
  Not undoable and not read-only. The description says it makes sound and is for when the user wants
  to listen.
- `SetMixerTool`: optional `changes`, an array of objects with the same fields as the single form.
  Either `channel` or `changes`, not both; `channel` leaves `required`. Collect the commands and
  errors of every entry first (the same channel twice is an error, since each command stores the old
  value), then one `HistoryUtil.execute_many`. Share the per-channel code between both forms.
  Entries of `changes` also refuse unknown fields and values of the wrong type, which the single form
  ignores or converts as before.

## Thread and ownership

Everything runs on the Godot main thread. The engine is unchanged.

## Migration and compatibility

Nothing is persisted. Unedited copies of the system prompt update themselves; edited ones keep
working (see C).

## Test plan

Headless, in `Godot/ai/tests/`; no sockets, no sound.

- `test_write_automation.gd` (new): the plan's cases, plus a position after a time signature change
  and a `list_automation` round trip including the volume floor.
- `test_analyze_tool.gd`: pre-roll in ticks, across a time signature change, clamped at bar 1, caveat
  line; cancel sends `/render/cancel` for its own job only; cancelled before start sends nothing;
  progress reported.
- `test_mcp_protocol.gd`: progress only with token, `Accept` and `send`; strictly increasing;
  `notifications/cancelled` by id, unknown id, ambiguous id; a call cancelled in the queue never
  runs and the gate ends up free.
- `test_mcp_http.gd` / `test_mcp_server.gd`: stream head and event bytes.
- `test_project_file_tools.gd` (new): info for the three kinds; a tool call on a clean project makes
  it modified; Save As writes, refuses an existing file and bad names; overview has the file line with
  and without the variable in the template.
- `test_transport_tool.gd` (new), `test_set_mixer_batch.gd` (new).
- **Live:** see T-010 in tasks.md.

## Risks

| Risk | Mitigation |
|---|---|
| A client ignores progress and still times out. | Cancel then frees the queue, and `pre_roll_bars` shortens the render. |
| Partial SSE writes interleave or are lost. | One output buffer per connection, appended in order; the connection closes only when it is empty and the final event is queued. |
| Syncing the unsaved flag on every history change alters other flows. | Run the history, quit and editor tests. |
