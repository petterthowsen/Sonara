# Clip Export — Tasks

Implements [design.md](./design.md). Start after spec 059 is merged.

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

Engine commands run from `Engine/` with `CARGO_BUILD_JOBS=2`; never run two cargo or Godot test
runs at the same time. Don't start an engine on port 7000 (the user's may be running); tests don't
need one. New UI goes into the `.tscn` scenes with `%UniqueName` nodes.

## Phase 1 — Engine: isolation and the pre-device tap

- [x?] **T-001** [REQ-004, REQ-016] Add `RenderJob.solo_instance` and the mute swap around
  `process_audio` in `Render::render_block`; `find_unready` waits only for the target's clip;
  a missing instance fails the job before rendering.
  - _Files_: `Engine/src/audio/render/mod.rs`, `Engine/src/audio/render/worker.rs`
  - _Output_: a job that plays one clip instance and leaves every mute flag as it was
  - _Verify_: `cargo test solo_` (the four `solo_*` tests and `clip_after_a_loud_clip_starts_silent`)
  - _Depends on_: —

- [x?] **T-002** [REQ-005] Add `RenderOutputs.pre_stems` and `Tap.pre_devices`: copy the channel
  buffer between `process_audio` and `mix_and_output`, no latency skip; include pre-stems in
  `paths()` and `validate`.
  - _Files_: `Engine/src/audio/render/mod.rs`, `Engine/src/audio/render/worker.rs`
  - _Output_: Clip only files
  - _Verify_: `cargo test pre_stem_is_the_clip_without_devices`,
    `cargo test track_stem_of_a_solo_matches_a_single_clip_project`, `cargo test validation_rejects`
  - _Depends on_: T-001

## Phase 2 — Engine: per-file options

- [x?] **T-003** [REQ-010, REQ-011, REQ-012] `render/post.rs`: `PostOptions` and `finalize`
  (measure pass, write pass, rename, clean up on error and cancel); `WavOutput` with a channel
  count and a float `.part` reader. Look up hound's reader API with Context7 first.
  - _Files_: `Engine/src/audio/render/post.rs` (new), `Engine/src/audio/render/wav.rs`,
    `Engine/src/audio/render/mod.rs`
  - _Output_: Normalize, Mono and Trim silence on a rendered file
  - _Verify_: `cargo test post::` (the six `post.rs` tests), `cargo test writes_and_renames`
  - _Depends on_: —

- [x?] **T-004** [REQ-013] Use it in the worker: Float32 intermediates when options are set,
  `finalize` per tap in `Render::run`, for master, stems and pre-stems alike; cancel during
  finalize leaves no file.
  - _Files_: `Engine/src/audio/render/worker.rs`
  - _Output_: options apply to every export kind
  - _Verify_: a new `worker.rs` test `master_export_with_mono_writes_one_channel`; all existing
    `cargo test render` tests still pass
  - _Depends on_: T-002, T-003

## Phase 3 — Protocol

- [x?] **T-005** [REQ-003–005, REQ-010–013] Parse the option groups in `parse_render_start`.
  - _Files_: `Engine/src/osc/routes/render.rs`
  - _Output_: `/render/start` carries `solo_instance`, `pre_stem`, `normalize`, `mono`,
    `trim_silence`
  - _Verify_: `cargo test render_start_`
  - _Depends on_: T-001, T-002, T-003

- [x?] **T-006** [REQ-014] Check the job hand-off in `command_worker/render.rs` (a start sent in
  reply to `/render/done` must not be rejected as "still running"); fix as in the design if
  needed. Then `cargo fmt` and the full `cargo test`.
  - _Files_: `Engine/src/audio/command_worker/render.rs`
  - _Output_: back-to-back jobs are accepted
  - _Verify_: a test that starts a second job right after the first reports done, or a written
    note in the task of why the race can't happen; `cargo test` summary reported
  - _Depends on_: T-005
  - _Note_: the race was real: `RenderHandle::is_finished` was the thread's `JoinHandle::is_finished`,
    and the worker sends `RenderDone` just before it exits. Fixed without blocking the command
    thread: the worker sets a `reported` flag (after handing the engine back, before sending the
    outcome) and `is_finished` is true once it is set. Test:
    `handle_is_finished_once_the_outcome_is_reported`. The full `cargo test` run is left to T-013.

- [x?] **T-007** [REQ-all] Document the option groups, the `/render/done` path order and the
  hand-off in `docs/subsystems/osc-protocol.md`.
  - _Files_: `docs/subsystems/osc-protocol.md`
  - _Output_: protocol doc matches the parser
  - _Verify_: every group in `parse_render_start` appears in the doc with its argument types
  - _Depends on_: T-005

## Phase 4 — Godot: service and plan

- [x?] **T-008** [REQ-003, REQ-014, REQ-015] `RenderService`: new option keys in `start` and
  `validate`; `start_batch`, the queue, `batch_progress`, `batch_finished`, batch `cancel`.
  - _Files_: `Godot/core/RenderService.gd`, `Godot/tests/test_render_service.gd`
  - _Output_: sequential jobs with overall progress, cancel and failure reporting
  - _Verify_: `Godot/tests/run_all.sh render_service` passes (`_test_start_message_options`,
    `_test_batch_runs_in_order`, `_test_batch_cancel_keeps_finished`,
    `_test_batch_failure_reports_file`)
  - _Depends on_: T-005 (message shape)

- [x?] **T-009** [REQ-005, REQ-007, REQ-008, REQ-009] `ClipExportPlan`: file names, jobs per
  level, Clip only availability, possibly-silent clips, existing files.
  - _Files_: `Godot/export/ClipExportPlan.gd` (new), `Godot/tests/test_clip_export_plan.gd` (new)
  - _Output_: everything the dialog needs, testable without UI
  - _Verify_: `Godot/tests/run_all.sh clip_export_plan` passes
  - _Depends on_: T-008

## Phase 5 — Godot: UI

- [x?] **T-010** [REQ-002, REQ-005, REQ-006, REQ-008–013] Extend the export dialog scene and
  script: source choice, clip section, per-file options, folder picking, confirmation prompts,
  batch progress, saved settings under `CONFIG_KEY`.
  - _Files_: `Godot/export/ExportAudioDialog.tscn`, `Godot/export/ExportAudioDialog.gd`,
    `Godot/tests/test_render_service.gd`
  - _Output_: clip mode in the export dialog; options for mix and stems too
  - _Verify_: `Godot/tests/run_all.sh render_service` passes (`_test_dialog_clip_mode`,
    existing `_test_dialog_options`)
  - _Depends on_: T-009

- [x?] **T-011** [REQ-001] `%ExportClips` in the clip context menu, `export_requested`, Timeline
  wiring, `Editor.show_export_audio_dialog(clip_instances)`.
  - _Files_: `Godot/arranger/timeline/ClipContextMenu.tscn`,
    `Godot/arranger/timeline/ClipContextMenu.gd`, `Godot/arranger/timeline/Timeline.gd`,
    `Godot/editor/Editor.gd`
  - _Output_: Export clips… from the arranger
  - _Verify_: a shallow case in `test_render_service.gd` or `test_clip_normalize.gd`'s menu test
    style: the entry exists and emits the selection
  - _Depends on_: T-010

## Phase 6 — Docs

- [x?] **T-012** [REQ-all] `CHANGELOG.md`, the export paragraph in
  `docs/subsystems/godot-architecture.md`, glossary entries in `CONTEXT.md`; comment on issue #49
  with what this covers and what remains (bounce in place).
  - _Files_: `CHANGELOG.md`, `docs/subsystems/godot-architecture.md`, `CONTEXT.md`
  - _Output_: feature documented
  - _Verify_: files mention Export clips and the three effects levels; the issue comment exists
  - _Depends on_: T-011
  - _Note_: docs done; the comment on issue #49 is not posted yet (left for the user).

## Phase 7 — Verification

- [ ] **T-013** [REQ-all] `cargo fmt`, full `cargo test` (from `Engine/`, `CARGO_BUILD_JOBS=2`),
  then full `Godot/tests/run_all.sh`, one after the other; report both summaries.
  - _Files_: —
  - _Output_: no new failures against master
  - _Verify_: the two summaries
  - _Depends on_: T-012

- [ ] **T-014** [REQ-all] Live check with the user: the steps under "Live" in the design's test
  plan. Ask before starting an engine; the user's may hold port 7000 (use `SONARA_ENGINE_PORT`
  if a second one is needed).
  - _Files_: —
  - _Output_: user confirmation; per-job setup time noted
  - _Verify_: files at each level sound right, options verified in an audio tool, cancel keeps
    finished files
  - _Depends on_: T-013
