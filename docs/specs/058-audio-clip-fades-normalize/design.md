# Audio Clip Fades and Normalize — Design

Implements [requirements.md](./requirements.md).

## Context

Engine:

- `Engine/src/audio/clip.rs` — `ClipInstance` (`gain_offset`, `gain_linear`, `reverse`, `duration_ticks`, …). No fade fields yet.
- `Engine/src/audio/processing/clip_audio.rs` — `render_audio_clips` walks the buffer frame by frame with a local `render_tick` plus fractional `render_acc`, and calls `mix_instance_frame` per instance. That function computes `current_pos_in_instance` and adds `inst_left/right * instance.gain_linear` to the track sum. Called from `audio/processing/mod.rs` `process_audio`, which both the audio callback and the export render (`audio/render/worker.rs`) use.
- `Engine/src/osc/routes/track.rs` — the `["track", t, "instance", i, "set_gain" | "set_reverse" | …]` routes, each sending one `AudioCommand`.
- `Engine/src/audio/commands/mod.rs` — `AudioCommand::UpdateClipInstanceGain` / `UpdateClipInstanceReverse` and their dispatch in `process_command`; `audio/commands/clip.rs` — `update_clip_instance_gain` / `update_clip_instance_reverse` (find the instance, set a field, log).

Godot:

- `Godot/data/ClipInstance.gd` — already has `fade_in_ticks` / `fade_out_ticks`, persisted in `to_json` / `from_json` and carried by `copy_overrides_from`; setters such as `set_gain_offset` and `set_reverse_enabled` send their own OSC and emit a signal plus `instance_modified`.
- `Godot/data/Track.gd` — the instance sync block after `/track/%d/add_instance` sends the non-default instance parameters.
- `Godot/history/ClipRangeActions.gd` (split resets the inner fades) and `history/ClipMergeActions.gd` (merge keeps the outer fades) already handle fades; `dawproject/DawProjectImporter.gd` / `DawProjectExporter.gd` already read and write them.
- `Godot/history/commands/PropertyCommand.gd` — setter-based undo with `set_unpack_array()` for two-argument setters; `history/HistoryUtil.gd` — `execute_many`, `record`.
- `Godot/support/waveform/WaveformData.gd` — parses the peak file (`parse_bytes`): per channel an RGBA16F plane A of `(min, max, rms, 0)` per block, with every level stacked; `level_rows[L]` is the row offset of level `L` and `level_blocks[L]` its block count. The top level holds the max of maxes and min of mins of the whole file. Reached from a clip as `clip.audio_source.data`.
- `Godot/arranger/timeline/clip/TimelineClip.gd` + `.tscn` — `_gui_input` (edge resize via `_get_edge_at_position`, loop-point drags, move hand-off), `_update_cursor_for_position`, `set_hovered`, the `ClipRenderer/Waveform` `WaveformView`, and a lazily created `_loop_overlay` drawn above the waveform.
- `Godot/arranger/timeline/ClipContextMenu.gd` + `.tscn` — `_update_ui` shows `ReverseCheckbox` only for all-audio selections; actions build `PropertyCommand`s and call `HistoryUtil.execute_many`.
- `Godot/components/ValueTooltip.gd` — `ValueTooltip.attach(host)`, `set_text`, `place_above(global_rect)`.
- `Godot/components/GridHelper.gd` — `ticks_to_seconds(ticks)` through the tempo map.
- `Godot/clip_editor/value_lanes/ValueLaneStemArea.gd` — the square handle look to match (`HANDLE_SIZE := 9.0`, accent fill lightened, white when active, dark 1 px outline).

## Approach

**Fades** are a gain envelope on the instance, applied in `mix_instance_frame` next to the existing `gain_linear`. The engine gets `fade_in_ticks` / `fade_out_ticks` on `ClipInstance` and one new message, `/track/{t}/instance/{i}/set_fades i:in i:out`. The gain is a pure function `fade_gain(pos, duration, fade_in, fade_out)` of the playhead's position inside the instance in ticks, **including the fractional tick** (`render_acc`), so fades are smooth even when one tick is ~25 frames, and a seek or loop wrap lands on the right gain with no state. The curve is a quarter sine (equal-power: `sin(t·π/2)` in, `cos(t·π/2)` out). When the fades overlap, both are scaled by `duration / (in + out)`. Fades stay in ticks because that is what the model, the project file and DAWproject already store; the UI converts to time for display only.

Rejected: baking fades into a per-instance gain buffer on the command thread. It would need allocation and recomputation on every tempo or length change for no gain; the per-frame cost here is one branch outside fades and one `sin` inside them.

**Normalize** is computed entirely in Godot from the peak file the arranger already loads for the waveform: `WaveformData.parse_bytes` also returns `peak` (the largest `|min|`/`|max|` over the blocks of the top level of every channel; usually one texel per channel). `ClipInstance.normalize_gain_db()` returns `clampf(-linear_to_db(peak) - 0.01, GAIN_MIN_DB, GAIN_MAX_DB)`, or `NAN` when the peak is unknown or zero. The 0.01 dB margin covers RGBA16F rounding (≤ 0.002 dB), so the peak never lands above 1.0. The context menu turns that into one `PropertyCommand` per instance on `set_gain_offset`.

Rejected: an engine-side peak query (`/clip/{id}/peak`). The engine's PCM is resampled to the device rate, so it would measure something slightly different, and it adds a round trip, a status and a protocol entry for a value Godot already has.

**Handles** live on a new `FadeOverlay` child of the clip scene (above `ClipRenderer`, `mouse_filter = IGNORE`), which draws the fade curves and the two square handles. Input stays in `TimelineClip._gui_input`: a fade-handle hit test runs **before** the edge test, but the handle rects only cover the top corners (`HANDLE_SIZE` square just below the header band), so the rest of each edge still resizes. A drag calls `clip_instance.set_fades()` live (OSC each move, as resize does), and release records one `PropertyCommand` (`set_fades`, unpacked `[in, out]`). Fades don't snap to the grid.

## Thread and ownership

| State | Owner thread | Reached from | Real-time safe |
|---|---|---|---|
| `ClipInstance::fade_in_ticks`, `fade_out_ticks` (engine) | command thread writes under the state lock (`update_clip_instance_fades`) | audio callback reads them in `mix_instance_frame` under its `try_lock` | yes — two `Tick` reads, arithmetic, one `sin`/`cos` per frame inside a fade |
| `fade_in_ticks`, `fade_out_ticks` (Godot model) | main thread | `TimelineClip` drag, `PropertyCommand` undo/redo, project load | n/a |
| `WaveformData.peak` | set once by `_apply` on the main thread (parsed on a worker in `load_async`) | `ClipInstance.normalize_gain_db()` | n/a |

## Data and protocol changes

- **New OSC message (Godot → engine):** `/track/{id}/instance/{id}/set_fades i:fade_in_ticks, i:fade_out_ticks`. Negative values clamp to 0. Route in `osc/routes/track.rs`, command `AudioCommand::UpdateClipInstanceFades { track_id, instance_id, fade_in_ticks: Tick, fade_out_ticks: Tick }`, handler `clip::update_clip_instance_fades`, documented in `docs/subsystems/osc-protocol.md` beside `set_gain`.
- **Godot model:** `ClipInstance.signal fades_changed(fade_in_ticks: int, fade_out_ticks: int)` and `set_fades(fade_in: int, fade_out: int)` — clamps each to `[0, duration_ticks]` and their sum to `duration_ticks` (the fade being edited wins: the caller clamps first), sends `set_fades` when the track is connected, emits `fades_changed` and `instance_modified`. `Track.gd` sync sends `set_fades` when either fade is non-zero.
- **Persisted:** nothing new; `fade_in_ticks` / `fade_out_ticks` are already in `ClipInstance.to_json`.

## File-by-file change list

| File | Change |
|---|---|
| `Engine/src/audio/clip.rs` | `ClipInstance` gains `fade_in_ticks: Tick`, `fade_out_ticks: Tick` (0 in `new`), and `fn fade_gain(&self, pos_ticks: f64) -> f32` (quarter-sine curve, proportional shrink on overlap), with unit tests. |
| `Engine/src/audio/processing/clip_audio.rs` | `render_audio_clips` passes `render_acc` to `mix_instance_frame`; that multiplies the instance sample by `instance.fade_gain(current_pos_in_instance as f64 + tick_frac)` when either fade is non-zero. Render tests for fade-in, fade-out, smoothness, mid-fade start, overlap. |
| `Engine/src/audio/commands/mod.rs` | `AudioCommand::UpdateClipInstanceFades` + dispatch. |
| `Engine/src/audio/commands/clip.rs` | `update_clip_instance_fades` (clamp to ≥ 0, set, log). |
| `Engine/src/osc/routes/track.rs` | `set_fades` route. |
| `Godot/data/ClipInstance.gd` | `fades_changed` signal, `set_fades()`, `normalize_gain_db()`. |
| `Godot/data/Track.gd` | sync `set_fades` in the instance sync block. |
| `Godot/support/waveform/WaveformData.gd` | `var peak: float = -1.0`; `parse_bytes` computes it from the top level of plane A, `_apply` stores it. |
| `Godot/arranger/timeline/ClipContextMenu.tscn` | `%Normalize` `Button` (flat, like `Split`) after `ReverseCheckbox`. |
| `Godot/arranger/timeline/ClipContextMenu.gd` | `normalize` node ref; `_update_ui` shows it for all-audio selections and disables it when no instance has a peak; `_on_normalize_pressed` → `PropertyCommand`s on `set_gain_offset`, `HistoryUtil.execute_many("Normalize Clip(s)")`, close menu. |
| `Godot/arranger/timeline/clip/TimelineClip.tscn` | `%FadeOverlay` `Control` (full rect, mouse ignore) after `ClipRenderer`. |
| `Godot/arranger/timeline/clip/TimelineClip.gd` | `FADE_HANDLE_SIZE`; `fade_handle_rects()` (audio only, hidden when the clip is narrower than 3 handles, shown on hover or when that fade > 0); `_fade_handle_at(pos)` checked before the edge test in `_gui_input` and in `_update_cursor_for_position`; drag state (`_fade_drag`, start values), live `set_fades`, release → `PropertyCommand` via `HistoryUtil.record`; hover/drag `ValueTooltip` via `fade_tooltip_text()`; `_draw_fade_overlay` draws a dim fill above each curve, the curve, and the handles; redraw on `fades_changed`, `duration_changed`, hover and scale changes. |
| `Godot/arranger/timeline/clip/FadeLabel.gd` (new, `class_name FadeLabel`) | `static func text(kind: String, seconds: float) -> String` → "Fade in 120 ms" / "Fade out 1.25 s"; kept pure for testing. |
| `docs/subsystems/osc-protocol.md` | `set_fades` row. |
| `docs/subsystems/godot-architecture.md` | short note on fade handles and Normalize in the arranger clip section. |
| `CHANGELOG.md` | Added: audio clip fades and Normalize. |

## Migration and compatibility

No format change. Projects with fades (DAWproject imports) start playing them. An older engine logs an unknown address for `set_fades` and plays unfaded; a newer engine with an older UI never receives fades (both 0) and plays unfaded.

## Test plan

- **Unit (engine):** `cargo test fade_gain` — curve endpoints, monotonic, quarter-sine midpoint (≈ 0.707), proportional shrink, zero fades = 1.0. `cargo test clip_fade` in `clip_audio.rs` — render a constant clip: first frame 0 with a fade-in, last frame ≈ 0 with a fade-out, frame-to-frame step < 0.01 on a 5 ms fade, start at fade midpoint ≈ 0.707, overlap case.
- **Unit (engine):** `cargo test update_clip_instance_fades` in the `mod tests` of `audio/commands/clip.rs` — sets both fields and clamps negatives (`osc/routes/track.rs` has no test module; the route is covered live).
- **Godot:** `Godot/tests/test_clip_fades.gd` — `set_fades` clamping and signal; undo of a `set_fades` `PropertyCommand`; `to_json`/`from_json` and `copy_overrides_from` keep fades; `FadeLabel.text` formatting (999 ms / 1.00 s boundary).
- **Godot:** `Godot/tests/test_clip_normalize.gd` — `WaveformData.parse_bytes` on a synthetic peak file gives the expected `peak`; `normalize_gain_db()` for peaks 0.5, 10^(−40/20), 0 and unknown; the context-menu action sets gains on two instances in one undo step; Normalize hidden for MIDI selections.
- **Godot (shallow, per [[ui-tests-surface-level]]):** a handle rect exists for an audio clip with a fade, none for MIDI.
- **Live:** load a drum loop, drag the fade-in handle — tooltip shows ms, the curve draws, playback fades in without zipper noise; seek into the middle of a fade; drag a fade past the other one; undo; export and check the faded start in the file; Normalize a quiet clip and check the channel meter peaks just under 0 dBFS.

## Risks

| Risk | Mitigation |
|---|---|
| Resampled playback (file rate ≠ device rate) can peak a hair above the source peak after Normalize | 0.01 dB margin; documented. Inter-sample overs are out of scope. |
| Fade handle steals clicks meant for resizing | Handle rects only cover the top corner squares below the header; test that a press below starts a resize. |
| Projects imported with fades now sound different | Intended; called out in the changelog. |
| `sin` per frame inside fades on many clips | Only inside fade regions; measured with the render tests' timing is unnecessary at this cost, but a perf check in the live step. |

## Open questions

- (none)

## Divergences

Small deviations made during implementation:

- **Helpers added.** Engine: `ClipInstance::has_fades()`, so the render skips `fade_gain` for unfaded instances. Godot: `ClipInstance.get_fades()` (the `[in, out]` undo value) and `ClipInstance.source_peak()` (used by `normalize_gain_db`), and `TimelineClip.dragged_fades(kind, start, delta, duration)`, a static and testable form of the drag clamp.
- **`FadeLabel` is reached by `preload`.** `FadeLabel.gd` keeps `class_name FadeLabel`, but `TimelineClip` reaches it through `const FadeLabelScript := preload(...)`. A new `class_name` is only registered once the editor rescans the global class cache, and until then the clip scene would fail to compile headless or in an exported build.
- **Fade gain is computed before the sample read.** In `mix_instance_frame` the gain is computed before the mutable borrow of `playback_position`, not inside the sample block. The result is the same.
- **Handle press test.** The "press below the handle resizes, press on it drags the fade" check runs through the hit-test functions (`_fade_handle_at`, `_get_edge_at_position`) instead of synthesized mouse events, because `_gui_input` reads `get_local_mouse_position()` and headless runs can't move the pointer. The sync test calls `Track._sync_clip_instance_to_engine` (the instance sync block) directly.
