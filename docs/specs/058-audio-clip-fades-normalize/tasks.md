# Audio Clip Fades and Normalize — Tasks

Implements [design.md](./design.md).

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

## Phase 1 — fades end to end (engine)

- [x] **T-001** [REQ-004, REQ-006] Fade fields and gain curve on the engine `ClipInstance`.
  - _Files_: `Engine/src/audio/clip.rs`
  - _Output_: `fade_in_ticks`, `fade_out_ticks` (0 in `new`); `ClipInstance::fade_gain(pos_ticks: f64) -> f32` with the quarter-sine curve and proportional shrink on overlap
  - _Verify_: `cargo test fade_gain` — endpoints 0 / 1, monotonic, midpoint ≈ 0.707, overlap meets in the middle, no fades = 1.0
  - _Depends on_: —

- [x] **T-002** [REQ-004] `set_fades` message: route, command, handler.
  - _Files_: `Engine/src/osc/routes/track.rs`, `Engine/src/audio/commands/mod.rs`, `Engine/src/audio/commands/clip.rs`
  - _Output_: `/track/{t}/instance/{i}/set_fades i i` → `AudioCommand::UpdateClipInstanceFades` → `update_clip_instance_fades` (negatives clamp to 0)
  - _Verify_: `cargo test update_clip_instance_fades`
  - _Depends on_: T-001

- [x] **T-003** [REQ-004, REQ-005, REQ-006, REQ-007] Apply the fade gain in the audio clip render with the fractional tick.
  - _Files_: `Engine/src/audio/processing/clip_audio.rs`
  - _Output_: `mix_instance_frame` takes the fractional tick and scales the instance by `fade_gain` when a fade is set
  - _Verify_: `cargo test clip_fade` — fade-in first frame 0, fade-out last frame ≈ 0, 5 ms fade steps < 0.01, mid-fade start ≈ 0.707, overlap case; `cargo test` all green; `cargo fmt`
  - _Depends on_: T-001

## Phase 2 — fades in the Godot model

- [x] **T-004** [REQ-009, REQ-012] `ClipInstance.set_fades()` + `fades_changed`, synced on project load.
  - _Files_: `Godot/data/ClipInstance.gd`, `Godot/data/Track.gd`
  - _Output_: clamped setter sending `set_fades`, signal + `instance_modified`; `Track.gd` sync sends non-zero fades
  - _Verify_: `Godot/tests/run_all.sh clip_fades` — clamping, signal, undo of an unpacked `PropertyCommand`, JSON round-trip, `copy_overrides_from`
  - _Depends on_: T-002

- [x] **T-005** [REQ-010] `FadeLabel.text()` formatting.
  - _Files_: `Godot/arranger/timeline/clip/FadeLabel.gd` (new)
  - _Output_: "Fade in 120 ms" under 1 s, "Fade out 1.25 s" from 1 s
  - _Verify_: `Godot/tests/run_all.sh clip_fades` — 0 ms, 999 ms, 1.00 s, 12.5 s cases
  - _Depends on_: —

## Phase 3 — fades in the arranger

- [x] **T-006** [REQ-008, REQ-011] Fade overlay: curves and handles drawn on audio clips.
  - _Files_: `Godot/arranger/timeline/clip/TimelineClip.tscn`, `Godot/arranger/timeline/clip/TimelineClip.gd`
  - _Output_: `%FadeOverlay` draws the dimmed area above each curve, the curve and the corner handles (on hover or fade > 0; none for MIDI or narrow clips); `fade_handle_rects()`
  - _Verify_: `Godot/tests/run_all.sh clip_fades` — handle rects for an audio clip with a fade, none for MIDI; live: curves visible
  - _Note_: the automated part passed; the live part (curves visible) is still open and is checked in T-011, so this stays `[x?]`
  - _Depends on_: T-004

- [x] **T-007** [REQ-008, REQ-009, REQ-010] Fade handle hover, drag and tooltip.
  - _Files_: `Godot/arranger/timeline/clip/TimelineClip.gd`
  - _Output_: handle hit test ahead of the edge test; live drag via `set_fades` clamped against the other fade; release records one `PropertyCommand`; `ValueTooltip` with `FadeLabel` text on hover and drag
  - _Verify_: `Godot/tests/run_all.sh clip_fades` — a press below the handle starts a resize, a press on it starts a fade drag; live: drag, tooltip, undo
  - _Note_: the automated part passed (hit tests `_fade_handle_at` before `_get_edge_at_position`, and `dragged_fades`); the live drag, tooltip and undo are still open and are checked in T-011, so this stays `[x?]`
  - _Depends on_: T-005, T-006

## Phase 4 — Normalize

- [x] **T-008** [REQ-001, REQ-002] Source peak from the peak file, and the normalize gain.
  - _Files_: `Godot/support/waveform/WaveformData.gd`, `Godot/data/ClipInstance.gd`
  - _Output_: `WaveformData.peak`; `ClipInstance.normalize_gain_db()` (−peak dB − 0.01, clamped; `NAN` when unknown or silent)
  - _Verify_: `Godot/tests/run_all.sh clip_normalize` — synthetic peak file → expected peak; gains for 0.5, −40 dBFS, 0, unknown
  - _Depends on_: —

- [x] **T-009** [REQ-001, REQ-003] Normalize in the clip context menu.
  - _Files_: `Godot/arranger/timeline/ClipContextMenu.tscn`, `Godot/arranger/timeline/ClipContextMenu.gd`
  - _Output_: `%Normalize` button, shown for all-audio selections, disabled without peaks; one undo step for the selection
  - _Verify_: `Godot/tests/run_all.sh clip_normalize` — two instances normalized in one undo step; hidden for MIDI
  - _Depends on_: T-008

## Phase 5 — docs

- [x] **T-010** [REQ-all] Protocol, subsystem docs and changelog.
  - _Files_: `docs/subsystems/osc-protocol.md`, `docs/subsystems/godot-architecture.md`, `CHANGELOG.md`
  - _Output_: `set_fades` row beside `set_gain`; arranger note on fade handles and Normalize; Added entry under Unreleased
  - _Verify_: `grep -n set_fades docs/subsystems/osc-protocol.md`; changelog line present
  - _Depends on_: T-002, T-007, T-009

## Phase 6 — live verification

- [x] **T-011** [REQ-all] Verify live with the engine and Godot running (`SONARA_ENGINE_PORT=7100 godot --path Godot`).
  - _Files_: —
  - _Output_: this file's markers updated to `[x]`; anything not checked noted here
  - _Verify_: drag a fade-in on a drum loop (tooltip in ms, curve drawn, no zipper noise); seek into a fade; drag one fade into the other; undo; edges below the handles still resize; export and check the faded start in the file; Normalize a quiet clip and see the meter peak just under 0 dBFS; Normalize hidden on MIDI clips
  - _Depends on_: T-010
