# Split at Playhead, Inspector Fades and Audio Editing Fixes — Design

Implements [requirements.md](./requirements.md).

## Context

All paths are under `Godot/`.

- `arranger/timeline/Timeline.gd` — `_on_clip_split_requested` is the only split today. It builds
  the tail with `ClipRangeActions.piece()`, creates it with `ClipInstanceCreateCommand`, shortens
  the head with `ClipInstanceTransformCommand("Split Clip", …)`, and records both with
  `HistoryUtil.record_many("Split Clip", cmds)`. The cut tick comes from
  `clip_ctx_menu.split_tick`. `get_selected_clip_instances()` returns the selection.
- `history/ClipRangeActions.gd` — `piece(inst, from, to)` already zeroes the fade on a cut edge of
  the piece it returns. `clear()` shortens an instance that crosses the range start with
  `ClipInstanceTransformCommand("Trim Clip", …)`. That command has no fade fields, so the head
  keeps its fade-out (the REQ-010 defect, in both split and clear).
- `data/ClipInstance.gd` — `fade_in_ticks`, `fade_out_ticks`, `set_fades(in, out)` (clamps to
  `duration_ticks`, the fade-out gives way), `get_fades()`, signal `fades_changed`.
  `set_duration` does not touch fades.
- `history/commands/PropertyCommand.gd` — the fade undo pattern is
  `PropertyCommand.new("Fade In", inst, "set_fades", old, new).set_unpack_array()`
  (`TimelineClip._finish_fade_drag`). `history/commands/MacroCommand.gd` undoes its commands in
  reverse order.
- `arranger/timeline/clip/TimelineClip.gd` — `_gui_input` emits `select_requested` on press and
  `exclusive_click_requested` on release when a plain (non-additive) press did not become a drag.
  Static `dragged_fades(kind, start, delta_ticks, duration)` holds the fade limit rule (the edited
  fade stays within the clip minus the other fade).
- `arranger/timeline/ClipSelectionManager.gd` — `register_clip_ui` connects both clip signals;
  `select_instances()` replaces the selection.
- `arranger/Arranger.gd` — `_unhandled_input` dispatches arranger hotkeys with
  `Hotkeys.pressed(event, "<id>")`; `Hotkeys.set_context(self, "arranger")` scopes them.
- `input/HotkeyActions.gd` — the action table (`id`, `label`, `group`, `context`, `defaults`,
  optional `requires`, `description`). No action uses `S` as a default today.
  `input/Hotkeys.gd` — `pressed()`, `find_conflicts(id, chord)`.
- `editor/Editor.gd` — `playhead_ticks`, `is_playing`, `set_playhead(ticks)`, `selected_tracks`.
- `editor/inspector/AudioClipInspector.gd` — rows are built in code in `_build()` with
  `add_row(caption, control)` and `make_text_field(on_commit)` from `InspectorSection.gd`;
  `_watch_models()` watches `gain_changed`, `reverse_changed` and `clip_changed` but not
  `fades_changed`; `_commit_reverse` is the pattern for a multi-instance edit
  (`HistoryUtil.execute_many`). Mixed values use `show_text()` / `MIXED_TEXT`.
- `arranger/timeline/clip/FadeLabel.gd` — `text(kind, seconds)` formats "Fade in 120 ms" /
  "Fade out 1.25 s". `TimelineClip` computes the seconds through `GridHelper.ticks_to_seconds`.
- `data/TempoMap.gd` — `seconds_at_tick(tick, fallback_bpm, ppq)` and
  `tick_at_seconds(seconds, fallback_bpm, ppq)`; `data/Project.gd` has `tempo` and `tempo_map`.
- `export/ExportAudioDialog.gd` — `_on_cancel_pressed` sets "Cancelling…" and disables the
  button but never calls `service.cancel()`. `core/RenderService.gd` — `cancel()` sends
  `/render/cancel` for `current_job_id`; the engine removes the `.part` file and answers
  `/render/failed`, which the dialog already handles.

## Approach

**Split.** Move the split logic out of `Timeline` into a new static helper
`history/ClipSplitActions.gd`, so the context menu and the hotkey produce the same commands
(REQ-003). It has two functions: `targets(selected, tracks, tick)` implements REQ-002, and
`split(instances, tick)` applies the commands and returns `{cmds, pieces}`. `Timeline` gets
`split_at_playhead()`, which calls both, records one "Split Clip" step and selects the pieces
(REQ-005); `_on_clip_split_requested` becomes a call to `split()` with the menu's tick.
The rejected alternative is to have the hotkey set `clip_ctx_menu.split_tick` and emit the menu's
signal: it couples a key press to a popup and leaves the logic untestable without the Timeline.

**Cut edges.** Shortening a head is a new helper `ClipRangeActions.trim_end(inst, new_end)` that
returns the commands for it: first a `PropertyCommand` on `set_fades` to
`[min(fade_in, new_duration), 0]` (only when that differs from the current fades), then the
`ClipInstanceTransformCommand`. The order matters: on undo the macro restores the duration before
the fades, so `set_fades` clamps against the full length and the original values survive.
`ClipSplitActions.split()` and `ClipRangeActions.clear()` both use it. Adding fade fields to
`ClipInstanceTransformCommand` was rejected: it has twelve positional parameters already and
every other caller would have to pass fades it doesn't change.

**Click places the playhead.** `Timeline` connects `exclusive_click_requested` of each clip UI
(next to `open_in_editor_requested`) and, when `Sonara.editor.is_playing` is false, calls
`Sonara.editor.set_playhead()` with the grid-snapped tick under the mouse. That signal only fires
for a plain click released without a drag, which is exactly REQ-012; additive clicks and drags
never emit it. The press position and the release position are within the drag threshold, so the
release position is used.

**Inspector fades.** Two text rows, "Fade in" and "Fade out", after Gain in
`AudioClipInspector._build()`. Time formatting and parsing go into `FadeLabel` as
`length_text(seconds)` and `parse_seconds(text)`, and `text()` is rewritten on top of
`length_text` so the handle tooltip and the inspector can't drift apart. Converting between ticks
and seconds needs the instance's position (a fade-in is measured from the start, a fade-out back
from the end), so `FadeLabel` also gets `seconds_of(inst, kind, project)` and
`ticks_of(inst, kind, seconds, project)` over `Project.tempo_map`. A commit computes the new
length per instance, limits it with `TimelineClip.dragged_fades()` (delta = new − old; for "out"
the delta sign is inverted there, so pass `old − new`), and runs one `PropertyCommand` per
instance through `HistoryUtil.execute_many`. The inspector is built in code today; the two rows
follow that, a scene conversion of the inspector is not part of this spec.

**Export Cancel.** `_on_cancel_pressed` calls `service.cancel()` in the running branch.

## Thread and ownership

No engine change. Everything runs on the Godot main thread through existing model setters.

## Data and protocol changes

- OSC: none new. Existing messages are sent by existing setters (`set_fades`, instance create and
  transform, `/transport/seek`, `/render/cancel`).
- Hotkey: new action in `HotkeyActions.gd`:
  `{ "id": "arranger_split_at_playhead", "label": "Split at playhead", "group": "Arranger",
  "context": "arranger", "defaults": ["S"], "description": "Splits the selected clips under the
  playhead, or the clips under it on the selected tracks." }`
- Persisted: none. A user binding that already uses `S` wins; confirm how `Hotkeys` resolves a
  default that collides with a user binding (`find_conflicts`) and make the new action start
  unbound in that case if it doesn't already.

## File-by-file change list

| File | Change |
|---|---|
| `Godot/history/ClipSplitActions.gd` (new) | `class_name ClipSplitActions`. `static func targets(selected: Array[ClipInstance], tracks: Array[Track], tick: int) -> Array[ClipInstance]`; `static func split(instances: Array[ClipInstance], tick: int) -> Dictionary` (`cmds`, `pieces`: head and tail of every split instance). Skips instances the tick is not strictly inside. Keeps the `wrap_content_tick` handling for looped tails from `Timeline._on_clip_split_requested`. |
| `Godot/history/ClipRangeActions.gd` | Add `static func trim_end(inst: ClipInstance, new_end: int, label: String) -> Array[Command]` (fades command, then transform; applied as built, like `_apply`). `clear()` uses it for the "Trim Clip" branch. |
| `Godot/arranger/timeline/Timeline.gd` | `_on_clip_split_requested` delegates to `ClipSplitActions.split`. New `split_at_playhead() -> bool`: targets from `get_selected_clip_instances()` and `Sonara.editor.selected_tracks` at `Sonara.editor.playhead_ticks`; records "Split Clip"; `clip_selection_manager.select_instances(pieces)`; returns false and records nothing when there is no target. New handler for `exclusive_click_requested` that sets the playhead when stopped; connect and disconnect it where `open_in_editor_requested` is. |
| `Godot/arranger/Arranger.gd` | `_unhandled_input`: `elif Hotkeys.pressed(event, "arranger_split_at_playhead"): timeline.split_at_playhead()` and accept the event. |
| `Godot/input/HotkeyActions.gd` | The new action entry in the Arranger group. |
| `Godot/arranger/timeline/clip/FadeLabel.gd` | Add `length_text`, `parse_seconds` (number with optional `ms` / `s`, bare number = ms, returns `NAN` when invalid or negative), `seconds_of`, `ticks_of`. `text()` uses `length_text`. |
| `Godot/editor/inspector/AudioClipInspector.gd` | `_fade_in_edit`, `_fade_out_edit` rows; `_commit_fade(text, kind)`; refresh them in `_refresh()` (mixed state through `show_text`); `watch(inst.fades_changed, _on_instance_changed)` in `_watch_models()`. |
| `Godot/export/ExportAudioDialog.gd` | `_on_cancel_pressed`: call `service.cancel()`. |
| `Godot/tests/test_clip_split.gd` (new) | Model tests for REQ-001–005 and REQ-010. |
| `Godot/tests/test_clip_fades.gd` | `length_text` / `parse_seconds` / `seconds_of` / `ticks_of` cases. |
| `Godot/tests/test_audio_clip_inspector.gd` | Fade rows: display, commit, limit, mixed, follow-the-model (REQ-007–009). |
| `Godot/tests/test_render_service.gd` | Dialog Cancel sends `/render/cancel` (REQ-011). |
| `Godot/tests/test_hotkeys_registry.gd` | The new action exists with default `S` in the arranger context (REQ-006). |
| `CHANGELOG.md` | Under `[Unreleased]`: Added (Split at playhead with S; clicking a clip places the playhead while stopped; Fade in / Fade out in the inspector), Fixed (fade left on a cut edge; export Cancel). |
| `docs/subsystems/godot-architecture.md` | One line where clip range edits are described: splits go through `ClipSplitActions`, shortening through `ClipRangeActions.trim_end`. |

## Migration and compatibility

Nothing is persisted. Existing projects with a fade-out left on a split head keep it; the fix
applies to new cuts only.

## Test plan

- **Godot (model):** `Godot/tests/run_all.sh clip_split` —
  `_test_split_selected_under_playhead`, `_test_split_falls_back_to_selected_tracks`,
  `_test_edge_and_outside_do_nothing`, `_test_matches_context_menu_split` (looped MIDI, reversed
  audio), `_test_no_snapping`, `_test_pieces_selected_and_resplit`,
  `_test_cut_edges_have_no_fade` (split, range clear, undo restores `(100, 200)`).
- **Godot:** `Godot/tests/run_all.sh clip_fades audio_clip_inspector render_service
  hotkeys_registry` for the extended suites. Keep the inspector and click tests shallow: assert
  field text and model values, not layout.
- **Regression:** `Godot/tests/run_all.sh clip_ range` (existing split, merge, edge-edit and range
  suites), then the full `Godot/tests/run_all.sh`.
- **Live:** click a clip while stopped, press S, repeat; S while playing; S in a focused text
  field does nothing; type `100` and `0.5 s` in the fade fields and hear it; split a faded clip
  and check the cut edges; cancel a long export and confirm no file is left and transport works.

## Risks

| Risk | Mitigation |
|---|---|
| A plain click on a clip now seeks, which could surprise during editing | Only while stopped; only on release without drag; documented in the changelog. |
| `S` collides with a user's existing binding | Resolve through the hotkey registry's conflict handling; covered by the registry test. |
| Undo order of the fades and transform commands silently clamps the restored fades | `trim_end` fixes the order; `_test_cut_edges_have_no_fade` asserts the values after undo. |
| The hotkey fires while typing in a text field | The arranger's `_unhandled_input` path is only reached when no control consumed the key; verify live. |

## Open questions

None.
