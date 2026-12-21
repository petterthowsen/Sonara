# Audio Clip Slicing — Design

Implements [requirements.md](./requirements.md). Depends on spec 059 (`FadeLabel.ticks_of`,
`ClipRangeActions`).

## Context

All paths are under `Godot/` unless they start with `Engine/` or `docs/`.

- **Peak file.** The engine writes one `.swp` file per source file
  (`Engine/src/audio/io/waveform_cache.rs`; format in `docs/subsystems/osc-protocol.md` ›
  "Waveform Cache Format"). Level 0 holds one texel per 64 source frames and channel: plane A is
  `(min, max, rms, 0)` as half floats, at `(b % tex_width, row_offset[0] + b / tex_width)`.
  64 frames is 1.33 ms at 48 kHz and 1.45 ms at 44.1 kHz, inside the 2 ms of REQ-007.
- `support/waveform/WaveformData.gd` — `parse_bytes()` reads the header and level table
  (`HEADER_SIZE`, `LEVEL_ENTRY_SIZE`, `TEXEL_BYTES`, `level_rows`, `level_blocks`) and turns the
  planes into GPU textures. It keeps no CPU copy of the values, so detection needs its own reader.
  Fields used here: `path`, `frames`, `source_sample_rate`, `base_block`, `is_ready()`.
- `data/Clip.gd` — `audio_source: AudioSourceInfo`, whose `data` is the `WaveformData`;
  `stretch_mode`, `recorded_bpm`. `data/Project.gd` — `tempo`, `tempo_map`, `ppq`.
- `data/AudioClipTiming.gd` — `frames_per_tick(clip, start_tick, tempo_map, fallback_tempo, ppq,
  source_rate)`: source frames per timeline tick, linear over the instance (the arranger's
  waveform uses the same value).
- **Tick to source frame.** For an instance, content tick = `clip_offset + (song_tick −
  start_ticks)`, display frame = content tick × frames-per-tick, and the source frame is the
  display frame, or `frames − display_frame` when `reverse_enabled`
  (`WaveformView._source_frame`; the engine's `AudioPlayback::reverse_source_frame`).
- `history/ClipRangeActions.gd` — `piece(inst, from, to)` returns an unplaced copy of a part of an
  instance with the right `clip_offset`, all overrides (`copy_overrides_from`: gain, reverse,
  mute, fades, colour) and no fade on cut edges. `ClipInstanceCreateCommand.new(track, clip,
  start, duration, null, false, piece)` and `ClipInstanceDeleteCommand.new(track, inst)` are the
  commands range edits use; `HistoryUtil.record_many(label, cmds)` makes one undo step.
- `arranger/timeline/ClipContextMenu.gd` + `.tscn` — `%Normalize` is the pattern for an
  audio-only entry: wired in `_ready`, shown and enabled in `_update_ui`, `_all_audio()` helper.
  Entries that need the Timeline emit a signal (`split_requested(instances)`), connected in
  `Timeline.gd` next to `split_requested`.
- `support/waveform/WaveformView.gd` — a Control: set `data`, `start_frame`, `frames_per_pixel`,
  `reverse`, `channel_mode` (`MONO_SUM`). Linear frame-to-pixel mapping.
- `Sonara.get_config(key, default)` / `set_config(key, value)` / `save_config()` — internal UI
  state. `clip_selection_manager.select_instances()` replaces the selection.
- `tests/test_waveform_data.gd` — `_write_peak_file()` builds a synthetic peak file; reuse it for
  the envelope reader's test.

## Approach

Detection runs in Godot on level 0 of the peak file. The data is already on disk for every loaded
clip, its resolution meets the accuracy requirement, and nothing has to cross OSC. The rejected
alternative is an engine job on the decoded PCM (`AudioFileService`): sample-exact, but it adds a
job type, two OSC messages and a status round trip per settings change, for an accuracy gain the
edge fades hide.

The work is split into four parts so that everything except the dialog is testable on models:

1. **Envelope reader** (`WaveformEnvelope`): reads a block range of level 0, plane A, from the
   peak file and returns per-block `peak` (largest `|min|`, `|max|` over channels) and `rms`
   (largest over channels) as `PackedFloat32Array`s. Static and thread-safe; it seeks to the rows
   it needs instead of loading the whole file.
2. **Detection** (`AudioSlicer`): pure functions on those arrays.
   - *Strip silence:* a block is sounding when `peak ≥ 10^(threshold/20)`. Runs of silent blocks
     shorter than Minimum silence are treated as sounding. Sounding runs shorter than Minimum
     sound are dropped. Each remaining run is extended by Pre-roll before and Release after,
     clamped to the array and so that a run never starts before the previous one ends.
     Returns kept ranges in blocks.
   - *Transients:* level `L[b] = 20·log10(max(rms[b], 1e-5))`. The rise at `b` is the highest
     `L` in `b … b+2` minus the mean of `L` over the 20 ms before `b`. A block is a candidate
     when the rise exceeds the threshold `lerp(24 dB, 3 dB, sensitivity)` and `L[b+2] > −60 dB`.
     Cuts are chosen left to right: the first candidate, then the next candidate at least
     Minimum spacing later, and so on; candidates in the first block are ignored. Left-to-right
     choice over a candidate set that only grows with sensitivity gives REQ-005's "never fewer
     cuts". Returns cut positions in blocks.
3. **Plan** (`ClipSliceActions`): maps an instance to its played block range (reversing the
   arrays for a reversed instance), converts detection results back to song ticks
   (`tick = start_ticks + round(block × base_block / frames_per_tick)`), builds the pieces with
   `ClipRangeActions.piece()`, sets the edge fades (REQ-009), applies Close gaps, and returns the
   commands: delete the original, create every piece.
4. **Dialog** (`SliceDialog`, a scene): settings, a `WaveformView` preview of the first
   instance's played part with a marker overlay, the piece count, Apply and Cancel.

Envelopes are read once per instance when the dialog opens, on the `WorkerThreadPool`. Detection
re-runs on every settings change, debounced by 50 ms and also on the worker pool, tagged with a
generation number so a stale result is dropped. Only the played part of each instance is
analysed, which keeps typical runs far below the 300 ms budget; a 10-minute file is about 450 000
blocks.

## Thread and ownership

No engine change.

| State | Owner thread | Reached from | Real-time safe |
|---|---|---|---|
| Envelope arrays per instance | Godot main thread (held by `SliceDialog`) | filled by a `WorkerThreadPool` task through `call_deferred`; detection tasks get their own copies of the arrays (packed arrays are copy-on-write) | n/a |
| Detection result | Godot main thread | worker task result delivered with `call_deferred` and a generation number | n/a |

## Data and protocol changes

- OSC: none.
- Models: none. Pieces are ordinary `ClipInstance`s.
- Config: `Sonara` config key `slice_dialog` (Dictionary: `mode`, `threshold_db`,
  `min_silence_ms`, `min_sound_ms`, `pre_roll_ms`, `release_ms`, `close_gaps`, `sensitivity`,
  `min_spacing_ms`, `edge_fade_ms`), written on Apply. Internal UI state, not a `Settings.gd`
  entry.

## File-by-file change list

| File | Change |
|---|---|
| `Godot/support/waveform/WaveformEnvelope.gd` (new) | `class_name WaveformEnvelope`. `static func read(path: String, first_block: int, block_count: int) -> Dictionary` → `{peak, rms, base_block, sample_rate, frames}` or `{error}`. Validates magic, version and the complete flag like `WaveformData.parse_bytes` (share the header parsing by extracting a small static helper in `WaveformData` if that is cleaner). |
| `Godot/arranger/slice/AudioSlicer.gd` (new) | `class_name AudioSlicer`. `static func strip_silence(peak: PackedFloat32Array, block_seconds: float, settings: Dictionary) -> Array[Vector2i]`; `static func transients(rms: PackedFloat32Array, block_seconds: float, settings: Dictionary) -> PackedInt32Array`; `static func default_settings() -> Dictionary` with the defaults from the requirements. |
| `Godot/history/ClipSliceActions.gd` (new) | `class_name ClipSliceActions`. `static func played_blocks(inst, project) -> Dictionary` (`first_block`, `block_count`, `reversed`, `frames_per_tick`, `base_block`); `static func ranges_to_ticks(...)` and `cuts_to_ranges(...)` (transient cuts become contiguous ranges covering the instance); `static func pieces(inst, ranges: Array[Vector2i], edge_fade_ticks: int, fade_in_on_cuts: bool, close_gaps: bool) -> Array[ClipInstance]`; `static func apply(inst, pieces) -> Array[Command]` (applied as built). Ranges shorter than one tick are dropped. |
| `Godot/arranger/slice/SliceDialog.tscn` + `SliceDialog.gd` (new) | `class_name SliceDialog extends ConfirmationDialog`. Nodes reached by `%UniqueName`: mode `SegmentedControl` or `OptionButton`, one settings container per mode, Edge fade field, Close gaps `CheckBox`, `%Preview` (`WaveformView`, `MONO_SUM`) with `%Markers` on top, `%Summary` label (piece count, skipped count, the REQ-011 messages). `open_for(instances: Array[ClipInstance], project: Project)`; emits `applied(pieces: Array[ClipInstance])`. Pure helpers (`piece_count`, summary text) are static so tests don't need the window. |
| `Godot/arranger/slice/SliceMarkerOverlay.gd` (new) | A Control with one `_draw`: cut lines and dimmed removed ranges, given in pixels by the dialog. `mouse_filter = IGNORE`. |
| `Godot/arranger/timeline/ClipContextMenu.tscn`, `ClipContextMenu.gd` | `%Slice` button after `%Normalize`; `signal slice_requested(instances)`; visible when `_all_audio()`, enabled when at least one instance is not looped and has `clip.audio_source.data.is_ready()`. |
| `Godot/arranger/timeline/Timeline.gd` | Connect `slice_requested`; create the `SliceDialog` scene on first use, call `open_for`; on `applied`, select the pieces. The dialog records the undo step itself (`HistoryUtil.record_many("Slice Clips", cmds)`). |
| `Godot/tests/test_waveform_envelope.gd` (new) | Reader against a synthetic peak file (range, channels, incomplete file). |
| `Godot/tests/test_audio_slicer.gd` (new) | Detection on synthetic arrays (REQ-004, REQ-005, monotonic sensitivity). |
| `Godot/tests/test_clip_slice.gd` (new) | Mapping, pieces, fades, close gaps, apply and undo (REQ-006, REQ-008–010). |
| `Godot/tests/test_slice_dialog.gd` (new) | Shallow: menu entry visibility, count and Apply state, remembered settings (REQ-001–003, REQ-011, REQ-012). |
| `CHANGELOG.md` | Added: Slice… for audio clips (Strip silence, Split at transients). |
| `docs/subsystems/godot-architecture.md` | Short "Audio slicing" paragraph: the four parts and that detection reads level 0 of the peak file. |
| `CONTEXT.md` | Glossary entries: **Slice**, **Strip silence**, **Edge fade**. |

## Migration and compatibility

Nothing in projects changes. The `slice_dialog` config key is new and optional; missing keys fall
back to `AudioSlicer.default_settings()`.

## Test plan

- **Godot:** `Godot/tests/run_all.sh waveform_envelope` — `_test_reads_block_range`,
  `_test_takes_loudest_channel`, `_test_rejects_incomplete_file`.
- **Godot:** `Godot/tests/run_all.sh audio_slicer` — `_test_three_bursts_three_parts` (edges
  within 2 ms of 5 ms before / 50 ms after), `_test_short_click_dropped`,
  `_test_short_gap_bridged`, `_test_four_hits_three_cuts`, `_test_min_spacing_skips_hits`,
  `_test_sensitivity_never_fewer_cuts` (sweep 0–100 % on a noisy synthetic signal),
  `_test_silence_gives_no_cuts`.
- **Godot:** `Godot/tests/run_all.sh clip_slice` — `_test_only_played_part_is_analysed`,
  `_test_reversed_instance_mirrors`, `_test_pieces_cover_same_source`, `_test_edge_fades_by_mode`,
  `_test_close_gaps`, `_test_apply_and_undo`, `_test_stretch_modes_map_ticks`.
- **Godot:** `Godot/tests/run_all.sh slice_dialog` — shallow checks only.
- **Live:** drop a file with several takes, Slice… → Strip silence, move Threshold and watch the
  markers; Apply; play the pieces; undo. Same with a drum loop and Split at transients; listen
  for clicks at cuts. Try a 10-minute file for responsiveness.

## Risks

| Risk | Mitigation |
|---|---|
| GDScript loops over 450 000 blocks are too slow for 300 ms | Worker thread plus debounce keeps the UI responsive; only the played part is analysed; if still slow, analyse level 1 (128 frames) for the transient pass and refine each cut on level 0. Measure in `_test_sensitivity_never_fewer_cuts` with a 10-minute array and log the time. |
| The transient detector misses soft onsets or fires on noise | Sensitivity and Minimum spacing are exposed; defaults are tuned on real material during the live check (the requirements allow changing defaults). |
| Raw-mode clips under a tempo change map ticks slightly off | Same linear approximation the arranger waveform uses (`AudioClipTiming.frames_per_tick`); pieces still reference the right source frames relative to each other. |
| Hundreds of create commands make Apply slow | 1000-piece cap (REQ-011); commands are applied once and recorded with `record_many`. |
| A cut 1 block early or late clicks | Edge fades (REQ-009). |

## Open questions

None.
