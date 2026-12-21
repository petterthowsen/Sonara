# Audio View in the Clip Editor — Tasks

Implements [design.md](./design.md). Start after spec 059 is merged. Phases 1–3 (audio view) and
phase 4 (reference audio) can ship as two changes.

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

Run Godot tests one group at a time (`Godot/tests/run_all.sh <words>`). New UI is `.tscn` scenes
with `%UniqueName` nodes; the scenes must open and preview in the Godot editor. Keep view tests
shallow and put logic in static helpers with model tests.

## Phase 1 — Shared helpers

- [x?] **T-001** [REQ-003, REQ-004] `AudioClipTiming.waveform_params(inst, project,
  pixels_per_beat)` with the arranger's formula; test it against `TimelineClip`'s values for
  Raw, Repitch and Stretch with a non-zero offset.
  - _Files_: `Godot/data/AudioClipTiming.gd`, `Godot/tests/test_audio_clip_timing.gd`
  - _Output_: one mapping from an instance to `start_frame` / `frames_per_pixel`
  - _Verify_: `Godot/tests/run_all.sh audio_clip_timing` passes
  - _Depends on_: —

- [x?] **T-002** [REQ-009] Move the quarter-sine curve points into `FadeLabel.curve_points()` and
  use it in `TimelineClip._draw_fade_curve`.
  - _Files_: `Godot/arranger/timeline/clip/FadeLabel.gd`,
    `Godot/arranger/timeline/clip/TimelineClip.gd`, `Godot/tests/test_clip_fades.gd`
  - _Output_: one fade curve shape for arranger and audio view
  - _Verify_: `Godot/tests/run_all.sh clip_fades timeline_clip` passes
  - _Depends on_: —

- [x?] **T-003** [REQ-005] `MidiEditor.suspended`: skip the zoom and scroll driving in `_process`
  while set; copy the grid helper's values into the targets on resume.
  - _Files_: `Godot/clip_editor/MidiEditor.gd`
  - _Output_: another view can own the grid helper's zoom and scroll
  - _Verify_: `Godot/tests/run_all.sh midi_editor clip_editor` passes
  - _Depends on_: —

## Phase 2 — Audio view

- [x?] **T-004** [REQ-001, REQ-003, REQ-005, REQ-007, REQ-011] Build `AudioClipView.tscn` /
  `.gd` and `AudioClipOverlay.gd`: waveform from `waveform_params`, dimmed ranges, grid lines,
  playhead line, message states, zoom / scroll / pan input on the grid helper, framing on bind,
  model signal watching. No editing yet.
  - _Files_: `Godot/clip_editor/audio/AudioClipView.tscn`,
    `Godot/clip_editor/audio/AudioClipView.gd`, `Godot/clip_editor/audio/AudioClipOverlay.gd`
    (all new), `Godot/tests/test_audio_clip_view.gd` (new)
  - _Output_: a standalone view that shows a bound audio instance
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view` passes (`_test_view_follows_instance`,
    `_test_loading_and_missing_states`)
  - _Depends on_: T-001

- [x?] **T-005** [REQ-001, REQ-002, REQ-006] Put the view into `ClipEditor.tscn`; in
  `ClipEditor.gd` add `_show_audio_view` / `_show_note_editor`, route the playhead and
  `seek_requested`, feed `dim_ranges`, handle unbind, hide the note toolbar groups and
  `LanePanes`, clamp the zoom when leaving. Audit the other `midi_editor.` uses for the unbound
  state. Allow double-click on audio clips in `Timeline._on_clip_open_in_editor_requested`.
  - _Files_: `Godot/clip_editor/ClipEditor.tscn`, `Godot/clip_editor/ClipEditor.gd`,
    `Godot/arranger/timeline/Timeline.gd`, `Godot/tests/test_audio_clip_view.gd`
  - _Output_: audio clips open in the clip editor
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view clip_editor clip_strip midi_editor
    multi_track value_lane harmony` passes
  - _Depends on_: T-003, T-004

## Phase 3 — Editing in the audio view

- [x?] **T-006** [REQ-008] Register `clip_editor_split_at_playhead` (default `S`); `ClipEditor`
  handles it while the audio view is shown with `ClipSplitActions.split`, one "Split Clip" step,
  arranger selection untouched.
  - _Files_: `Godot/input/HotkeyActions.gd`, `Godot/clip_editor/ClipEditor.gd`,
    `Godot/tests/test_audio_clip_view.gd`, `Godot/tests/test_hotkeys_registry.gd`
  - _Output_: click, S in the audio view
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view hotkeys` passes
    (`_test_split_keeps_left_piece_bound`)
  - _Depends on_: T-005

- [x?] **T-007** [REQ-009] Fade curves and handles in the overlay for non-looped instances; drag
  with `TimelineClip.dragged_fades`, tooltip through `FadeLabel`, one `PropertyCommand` per
  drag.
  - _Files_: `Godot/clip_editor/audio/AudioClipView.gd`,
    `Godot/clip_editor/audio/AudioClipOverlay.gd`, `Godot/tests/test_audio_clip_view.gd`
  - _Output_: fades editable in the audio view
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view` passes (`_test_fade_drag_is_one_undo_step`)
  - _Depends on_: T-002, T-005

- [x?] **T-008** [REQ-010] Right-click opens the arranger's clip menu for the bound instance with
  the clicked song tick as the split position, selection kept.
  - _Files_: `Godot/clip_editor/audio/AudioClipView.gd`, `Godot/clip_editor/ClipEditor.gd`,
    `Godot/tests/test_audio_clip_view.gd`
  - _Output_: clip actions from the audio view
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view` passes (`_test_right_click_requests_menu`)
  - _Depends on_: T-005

## Phase 4 — Reference audio

- [x?] **T-009** [REQ-013, REQ-014] `ReferenceAudioLayer` with the static `layout()` and the
  pooled `WaveformView`s; rebuild on track, instance, clip and scale changes only.
  - _Files_: `Godot/clip_editor/audio/ReferenceAudioLayer.gd` (new),
    `Godot/tests/test_reference_audio.gd` (new)
  - _Output_: a layer that places a track's audio clips on a tick axis
  - _Verify_: `Godot/tests/run_all.sh reference_audio` passes (layout in clip and track mode,
    moved instance)
  - _Depends on_: T-001

- [x?] **T-010** [REQ-012, REQ-013, REQ-014] `MidiEditor.set_reference_layer` (child index 0 of
  `HScroll`, y and height on the visible area, drawn below the grid lines);
  `%ReferenceAudioOption` in the toolbar; `ClipEditor` owns the choice, keeps the list current,
  sets the layer's axis on every bind, clears on track removal and project change, hides the
  picker in the audio view.
  - _Files_: `Godot/clip_editor/MidiEditor.gd`, `Godot/clip_editor/ClipEditor.tscn`,
    `Godot/clip_editor/ClipEditor.gd`, `Godot/tests/test_reference_audio.gd`
  - _Output_: waveform behind notes
  - _Verify_: `Godot/tests/run_all.sh reference_audio midi_editor clip_editor` passes
  - _Depends on_: T-009, T-005

- [x?] **T-011** [REQ-015] Add the 200-clip reference track case to
  `test_clip_editor_performance.gd`; if it misses the budget, apply the visible-range culling
  from the design's risk table.
  - _Files_: `Godot/tests/test_clip_editor_performance.gd`,
    `Godot/clip_editor/audio/ReferenceAudioLayer.gd`
  - _Output_: the note editor's scroll budget holds with reference audio
  - _Verify_: `Godot/tests/run_all.sh clip_editor_performance` passes; timings reported
  - _Depends on_: T-010
  - _Note_: the culling was applied: without it, 200 views cost about 1 ms of CPU per frame
    (each WaveformView follows its visible slice in `_process`). With it, headless and uncapped,
    a scroll frame took 0.7–0.8 ms without and 0.8–1.2 ms with the 200-clip reference track.

## Phase 4b — Follow-ups from the live check

- [x?] **T-015** [REQ-005, REQ-016] The header with the Track mode toggle covered the first ~100
  px of the ruler and the clip strip in the audio view (the view spanned the whole width, the
  ruler starts right of the header). `%AudioPane` holds `%AudioGutter` (styled like the header,
  kept as wide as `MainHeader`) and the view, so the view's tick 0 is under the ruler's.
  - _Files_: `Godot/clip_editor/ClipEditor.tscn`, `Godot/clip_editor/ClipEditor.gd`,
    `Godot/tests/test_audio_clip_view.gd`
  - _Output_: no ruler or clip strip offset in the audio view
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view` passes
    (`_test_ruler_lines_up_with_audio_view`)
  - _Depends on_: T-005

- [x?] **T-016** [REQ-016] Audio tracks in track mode: the track list lists them; the focus track
  decides between the note editor and the audio view; the view's track mode through a
  `ReferenceAudioLayer` (`use_in_audio_view`: repeats, viewport space); seek, split, per-instance
  fades and the menu on the song axis; zoom limit from the track's instances; entering keeps the
  clip on screen, leaving opens an audio clip in clip mode.
  - _Files_: `Godot/data/Track.gd`, `Godot/clip_editor/tracklist/ClipEditorTrackList.gd`,
    `Godot/clip_editor/MidiEditor.gd`, `Godot/clip_editor/ClipEditor.gd`,
    `Godot/clip_editor/audio/AudioClipView.tscn`, `Godot/clip_editor/audio/AudioClipView.gd`,
    `Godot/clip_editor/audio/AudioClipOverlay.gd`, `Godot/clip_editor/audio/ReferenceAudioLayer.gd`,
    `Godot/clip_editor/ClipStrip.gd`, `Godot/tests/test_audio_clip_view.gd`,
    `Godot/tests/test_reference_audio.gd`, `Godot/tests/test_clip_editor_track_list.gd`
  - _Output_: audio tracks editable in track mode
  - _Verify_: `Godot/tests/run_all.sh audio_clip_view reference_audio clip_editor clip_strip
    midi_editor multi_track` passes
  - _Depends on_: T-008, T-009

- [x?] **T-017** [REQ-016] Docs: requirements, this design's "Track mode", the Clip Editor
  section of `godot-architecture.md`, `CONTEXT.md` (clip editor, audio view), the CHANGELOG line.
  - _Files_: `docs/specs/062-clip-editor-audio-view/*`, `docs/subsystems/godot-architecture.md`,
    `CONTEXT.md`, `CHANGELOG.md`
  - _Output_: track mode documented
  - _Verify_: the files describe audio tracks in track mode
  - _Depends on_: T-016

## Phase 5 — Docs

- [x?] **T-012** [REQ-all] `CHANGELOG.md`, the Clip Editor section of
  `docs/subsystems/godot-architecture.md`, glossary entries in `CONTEXT.md`.
  - _Files_: `CHANGELOG.md`, `docs/subsystems/godot-architecture.md`, `CONTEXT.md`
  - _Output_: feature documented
  - _Verify_: the three files describe the audio view and reference audio
  - _Depends on_: T-008, T-011

## Phase 6 — Verification

- [ ] **T-013** [REQ-all] Full `Godot/tests/run_all.sh`; report the summary.
  - _Files_: —
  - _Output_: no new failures against master
  - _Verify_: the run's summary
  - _Depends on_: T-012

- [ ] **T-014** [REQ-all] Live check with the user: the steps under "Live" in the design's test
  plan, including the ruler and grid at sample zoom and the reference waveform's dimming, the
  ruler's start next to the header, and REQ-016's live steps.
  - _Files_: —
  - _Output_: user confirmation
  - _Verify_: the view matches the arranger clip, the playhead crosses a transient when heard,
    click + S, fades, menu, reference audio in both modes
  - _Depends on_: T-013
