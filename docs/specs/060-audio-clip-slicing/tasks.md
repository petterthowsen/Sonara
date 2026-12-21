# Audio Clip Slicing — Tasks

Implements [design.md](./design.md). Start after spec 059 is merged (uses `FadeLabel.ticks_of`).

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

Run Godot tests one group at a time (`Godot/tests/run_all.sh <words>`). New UI is a `.tscn` scene
with nodes reached through `%UniqueName`; no layouts built in code. Keep the dialog test shallow
and put the logic in the model tests.

## Phase 1 — Data and detection

- [x?] **T-001** [REQ-006, REQ-007] `WaveformEnvelope.read(path, first_block, block_count)`:
  level 0, plane A, loudest channel per block, returned as `peak` and `rms` arrays. Test with a
  synthetic file built like `test_waveform_data.gd`'s `_write_peak_file`.
  - _Files_: `Godot/support/waveform/WaveformEnvelope.gd` (new),
    `Godot/tests/test_waveform_envelope.gd` (new), `Godot/support/waveform/WaveformData.gd` only
    if header parsing is shared
  - _Output_: CPU-side envelope for any block range of a peak file
  - _Verify_: `Godot/tests/run_all.sh waveform_envelope waveform_data` passes
  - _Depends on_: —

- [x?] **T-002** [REQ-004] `AudioSlicer.strip_silence` and `default_settings`, with the tests
  `_test_three_bursts_three_parts`, `_test_short_click_dropped`, `_test_short_gap_bridged`,
  `_test_silence_gives_no_cuts`.
  - _Files_: `Godot/arranger/slice/AudioSlicer.gd` (new), `Godot/tests/test_audio_slicer.gd` (new)
  - _Output_: kept ranges in blocks for Strip silence
  - _Verify_: `Godot/tests/run_all.sh audio_slicer` passes
  - _Depends on_: —

- [x?] **T-003** [REQ-005] `AudioSlicer.transients`, with `_test_four_hits_three_cuts`,
  `_test_min_spacing_skips_hits`, `_test_sensitivity_never_fewer_cuts`; log the time for a
  450 000-block array in the last one.
  - _Files_: `Godot/arranger/slice/AudioSlicer.gd`, `Godot/tests/test_audio_slicer.gd`
  - _Output_: cut positions in blocks for Split at transients
  - _Verify_: `Godot/tests/run_all.sh audio_slicer` passes; the logged time is reported
  - _Depends on_: T-002

## Phase 2 — Plan and commands

- [x?] **T-004** [REQ-006, REQ-007] `ClipSliceActions.played_blocks`, `ranges_to_ticks`,
  `cuts_to_ranges`: instance ↔ block range ↔ song ticks for every stretch mode, offset and
  reverse.
  - _Files_: `Godot/history/ClipSliceActions.gd` (new), `Godot/tests/test_clip_slice.gd` (new)
  - _Output_: detection results expressed as song-tick ranges of an instance
  - _Verify_: `Godot/tests/run_all.sh clip_slice` passes (`_test_only_played_part_is_analysed`,
    `_test_reversed_instance_mirrors`, `_test_stretch_modes_map_ticks`)
  - _Depends on_: T-001

- [x?] **T-005** [REQ-008, REQ-009, REQ-010] `ClipSliceActions.pieces` and `apply`: pieces through
  `ClipRangeActions.piece`, edge fades by mode, outer fades kept, Close gaps, delete + create
  commands.
  - _Files_: `Godot/history/ClipSliceActions.gd`, `Godot/tests/test_clip_slice.gd`
  - _Output_: one undoable replacement of an instance by its pieces
  - _Verify_: `Godot/tests/run_all.sh clip_slice` passes (`_test_pieces_cover_same_source`,
    `_test_edge_fades_by_mode`, `_test_close_gaps`, `_test_apply_and_undo`)
  - _Depends on_: T-004

## Phase 3 — UI

- [x?] **T-006** [REQ-001] Add `%Slice` to the clip context menu with `slice_requested`, shown and
  enabled per the design.
  - _Files_: `Godot/arranger/timeline/ClipContextMenu.tscn`,
    `Godot/arranger/timeline/ClipContextMenu.gd`, `Godot/tests/test_slice_dialog.gd` (new)
  - _Output_: the menu entry
  - _Verify_: `Godot/tests/run_all.sh slice_dialog clip_normalize` passes
  - _Depends on_: —

- [x?] **T-007** [REQ-002, REQ-003, REQ-011] Build `SliceDialog.tscn` / `.gd` and
  `SliceMarkerOverlay.gd`: settings per mode, preview of the first instance's played part,
  markers, summary with piece and skipped counts, Apply disabled for no cuts and for more than
  1000 pieces. Envelope loading and detection on the worker pool with a 50 ms debounce and a
  generation number.
  - _Files_: `Godot/arranger/slice/SliceDialog.tscn`, `Godot/arranger/slice/SliceDialog.gd`,
    `Godot/arranger/slice/SliceMarkerOverlay.gd` (all new), `Godot/tests/test_slice_dialog.gd`
  - _Output_: a dialog that previews cuts live
  - _Verify_: `Godot/tests/run_all.sh slice_dialog` passes
  - _Depends on_: T-003, T-005

- [x?] **T-008** [REQ-008, REQ-012] Wire it: `Timeline` opens the dialog on `slice_requested`;
  Apply records "Slice Clips" as one step, saves the settings under the `slice_dialog` config
  key, and the Timeline selects the pieces; the dialog opens with the saved settings.
  - _Files_: `Godot/arranger/timeline/Timeline.gd`, `Godot/arranger/slice/SliceDialog.gd`,
    `Godot/tests/test_slice_dialog.gd`
  - _Output_: the feature end to end
  - _Verify_: `Godot/tests/run_all.sh slice_dialog clip_slice` passes
  - _Depends on_: T-006, T-007

## Phase 4 — Docs

- [x?] **T-009** [REQ-all] `CHANGELOG.md` line, "Audio slicing" paragraph in
  `docs/subsystems/godot-architecture.md`, glossary entries in `CONTEXT.md`.
  - _Files_: `CHANGELOG.md`, `docs/subsystems/godot-architecture.md`, `CONTEXT.md`
  - _Output_: feature documented
  - _Verify_: the three files mention Slice, Strip silence and Split at transients
  - _Depends on_: T-008

## Phase 5 — Verification

- [ ] **T-010** [REQ-all] Full `Godot/tests/run_all.sh`; report the summary.
  - _Files_: —
  - _Output_: no new failures against master
  - _Verify_: the run's summary
  - _Depends on_: T-009

- [ ] **T-011** [REQ-all] Live check with the user: the steps under "Live" in the design's test
  plan, including tuning the defaults on real sound effects. Change defaults in
  `AudioSlicer.default_settings()` (and the requirement text) to what the user settles on.
  - _Files_: `Godot/arranger/slice/AudioSlicer.gd`, `docs/specs/060-audio-clip-slicing/requirements.md`
  - _Output_: user confirmation and final defaults
  - _Verify_: user confirms markers land on the sounds and no clicks are heard at cuts
  - _Depends on_: T-010
