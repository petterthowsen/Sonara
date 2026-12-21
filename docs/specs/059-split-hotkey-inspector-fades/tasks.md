# Split at Playhead, Inspector Fades and Audio Editing Fixes — Tasks

Implements [design.md](./design.md).

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

Run Godot tests one suite group at a time (`Godot/tests/run_all.sh <words>`); don't run the engine
build or several test runs in parallel.

## Phase 1 — Split logic

- [x?] **T-001** [REQ-010] Add `ClipRangeActions.trim_end(inst, new_end, label)`: a `set_fades`
  `PropertyCommand` to `[min(fade_in, new_duration), 0]` when the fades change, then the
  `ClipInstanceTransformCommand`; commands are applied as built and returned. Use it in
  `ClipRangeActions.clear()` for the "Trim Clip" branch.
  - _Files_: `Godot/history/ClipRangeActions.gd`
  - _Output_: range clear through a faded clip leaves no fade-out on the head; undo restores it
  - _Verify_: `Godot/tests/run_all.sh range clip_edge clip_fades` passes (existing suites)
  - _Depends on_: —

- [x?] **T-002** [REQ-001, REQ-002, REQ-003, REQ-004, REQ-010] Create `ClipSplitActions` with
  `targets()` and `split()` as in the design; move the body of
  `Timeline._on_clip_split_requested` into `split()` (looped-tail `wrap_content_tick` included)
  and shorten heads with `trim_end`. `Timeline._on_clip_split_requested` calls it and records
  "Split Clip".
  - _Files_: `Godot/history/ClipSplitActions.gd` (new), `Godot/arranger/timeline/Timeline.gd`
  - _Output_: context-menu Split behaves as before, minus the stale fade-out
  - _Verify_: `Godot/tests/run_all.sh clip_` passes
  - _Depends on_: T-001

- [x?] **T-003** [REQ-001–005, REQ-010] Write `test_clip_split.gd` with the cases named in the
  design's test plan, on models only (tracks and instances, no Timeline), driving
  `ClipSplitActions` and `ClipRangeActions`.
  - _Files_: `Godot/tests/test_clip_split.gd` (new)
  - _Output_: model coverage of targets, split result, no snapping, cut-edge fades and undo
  - _Verify_: `Godot/tests/run_all.sh clip_split` passes
  - _Depends on_: T-002

## Phase 2 — Hotkey and click

- [x?] **T-004** [REQ-005, REQ-006] Register `arranger_split_at_playhead` (default `S`) in
  `HotkeyActions.gd`; add `Timeline.split_at_playhead()` (targets at
  `Sonara.editor.playhead_ticks`, one "Split Clip" step, select all pieces, no step when nothing
  is split); dispatch it in `Arranger._unhandled_input`. Check how the registry treats a default
  that collides with a user binding and make the new action start unbound in that case.
  - _Files_: `Godot/input/HotkeyActions.gd`, `Godot/arranger/timeline/Timeline.gd`,
    `Godot/arranger/Arranger.gd`, `Godot/tests/test_hotkeys_registry.gd`,
    `Godot/tests/test_clip_split.gd`
  - _Output_: S splits; both pieces selected; a second S elsewhere in the clip splits again
  - _Verify_: `Godot/tests/run_all.sh hotkeys clip_split` passes
  - _Depends on_: T-002

- [x?] **T-005** [REQ-012] In `Timeline`, connect each clip UI's `exclusive_click_requested`
  (where `open_in_editor_requested` is connected, and disconnect likewise) to a handler that,
  when `Sonara.editor.is_playing` is false, calls `Sonara.editor.set_playhead()` with the
  grid-snapped tick under the mouse.
  - _Files_: `Godot/arranger/timeline/Timeline.gd`, a shallow case in
    `Godot/tests/test_clip_split.gd` or the nearest existing Timeline click suite
  - _Output_: plain click on a clip places the playhead while stopped; not while playing, not on
    Shift/Ctrl click, not on drag
  - _Verify_: the new test case passes; `Godot/tests/run_all.sh clip_drag multi_track` still pass
  - _Depends on_: —

## Phase 3 — Inspector fades

- [x?] **T-006** [REQ-007, REQ-008] Extend `FadeLabel` with `length_text`, `parse_seconds`,
  `seconds_of`, `ticks_of`; rebuild `text()` on `length_text`. Add cases to `test_clip_fades.gd`
  (`250 ms`, `1.50 s`, `"100"` → 0.1 s, `"0.5 s"` → 0.5 s, invalid → NAN, round trip at 120 BPM
  and across a tempo change).
  - _Files_: `Godot/arranger/timeline/clip/FadeLabel.gd`, `Godot/tests/test_clip_fades.gd`
  - _Output_: one formatter and parser for fade lengths
  - _Verify_: `Godot/tests/run_all.sh clip_fades` passes
  - _Depends on_: —

- [x?] **T-007** [REQ-007, REQ-008, REQ-009] Add the "Fade in" and "Fade out" rows to
  `AudioClipInspector`: build, refresh (mixed state), `_commit_fade(text, kind)` limited through
  `TimelineClip.dragged_fades`, one undo step for all instances, and watch `fades_changed`.
  - _Files_: `Godot/editor/inspector/AudioClipInspector.gd`,
    `Godot/tests/test_audio_clip_inspector.gd`
  - _Output_: fades readable and editable in the inspector
  - _Verify_: `Godot/tests/run_all.sh audio_clip_inspector inspector` passes
  - _Depends on_: T-006

## Phase 4 — Export Cancel

- [x?] **T-008** [REQ-011] Call `service.cancel()` in `ExportAudioDialog._on_cancel_pressed`; add a
  dialog-level case to `test_render_service.gd` asserting `/render/cancel` with the running job
  id.
  - _Files_: `Godot/export/ExportAudioDialog.gd`, `Godot/tests/test_render_service.gd`
  - _Output_: Cancel stops the export
  - _Verify_: `Godot/tests/run_all.sh render_service` passes
  - _Depends on_: —

## Phase 5 — Docs

- [x?] **T-009** [REQ-all] Add the `CHANGELOG.md` lines under `[Unreleased]` (Added: Split at
  playhead with S, click places the playhead while stopped, inspector fade fields; Fixed: fade
  left on a cut edge, export Cancel) and the one-line note in
  `docs/subsystems/godot-architecture.md`.
  - _Files_: `CHANGELOG.md`, `docs/subsystems/godot-architecture.md`
  - _Output_: user-visible changes documented
  - _Verify_: every REQ with a user-visible effect has a changelog line
  - _Depends on_: T-004, T-005, T-007, T-008

## Phase 6 — Verification

- [ ] **T-010** [REQ-all] Run the full `Godot/tests/run_all.sh` and report the summary.
  - _Files_: —
  - _Output_: no new failures against master
  - _Verify_: the run's pass/fail summary
  - _Depends on_: T-009

- [ ] **T-011** [REQ-all] Live check with the user (the agent can't hear or click): the steps
  under "Live" in the design's test plan. Leave tasks at `[x?]` until the user confirms.
  - _Files_: —
  - _Output_: user confirmation
  - _Verify_: click a clip, S, repeat; S while playing; S in a text field; fade fields; split a
    faded clip; cancel a long export
  - _Depends on_: T-010
