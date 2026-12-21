# Clip Export — Design

Implements [requirements.md](./requirements.md). Depends on spec 059 (export Cancel works).

## Context

Engine (`Engine/src/`):

- `audio/render/mod.rs` — `RenderJob` (`job_id`, `start_tick`, `end_tick`, `tail: RenderTail`,
  `outputs: RenderOutputs`, `analysis`, `cancel`), `RenderOutputs { master, stems, format }` with
  `paths()` (the order `RenderDone` reports), `RenderJob::validate`, `RenderHandle`
  (`is_finished()` is the worker thread's `JoinHandle::is_finished`).
- `audio/render/worker.rs` — `run_render` → `Render::begin` / `run` / `end`. `run` opens the taps
  (`open_outputs`), waits (`wait_until_ready` → `find_unready`), `prepare_devices`
  (`reset_engine_devices`, plugins to offline mode, playhead to the start, play),
  `render_range`, `render_tail`, then finishes the files. `render_block` calls `process_audio`
  then `mix_and_output` and copies `channel.buffer_left/right` of each `Tap` (post-fader,
  post-pan). It already suspends `state.loop_region` around `process_audio` per block, so a live
  change made during the render is not lost. `Tap` skips `path_latency` frames. A render starts
  cold: devices are reset and no clip before `start_tick` is played.
- `audio/processing/clip_audio.rs` (`render_audio_clips`) and `audio/processing/clip_midi.rs`
  skip instances with `instance.muted`. `render_audio_clips` adds the clip's audio (gain, fades,
  reverse, stretch mode) into `channel.buffer_left/right` during `process_audio`, before any
  device runs; devices, fader and pan run in `mix_and_output`. So right after `process_audio`
  the channel buffer holds the clip audio without devices.
- `audio/render/wav.rs` — `WavOutput`: stereo, writes `<path>.part`, renames in `finish()`,
  deletes the partial file when dropped unfinished. `WavFormat` Int16 / Int24 / Float32.
- `osc/routes/render.rs` — `parse_render_start`: nine fixed arguments, then
  `(channel_id:i, stem_path:s)` pairs. `audio/command_worker/render.rs` — `start_render`
  rejects a job while `self.render` is not finished.
- `audio/types.rs` — `TrackId = usize`, `ClipInstanceId = String`, `ChannelId = usize`.

Godot (`Godot/`):

- `core/RenderService.gd` — `start(options)`, `validate(options)`, `cancel()`, signals
  `job_started`, `progress_changed`, `job_finished`, `job_failed`, `running_changed`;
  `is_running` also disables the transport (`Editor._on_render_running_changed`). One job at a
  time. Tests swap `transport` for a mock.
- `export/ExportAudioDialog.gd` + `.tscn` — a `Window` scene; `open_for(project, service,
  selection)`, `build_options()`, `stem_path()`, nodes by `%UniqueName` (`%RangeOption`,
  `%TailSpin`, `%UntilSilent`, `%BitDepthOption`, `%PathEdit`, `%MasterCheck`, `%StemTree`,
  `%StatusLabel`, `%ProgressBar`, `%FileDialog`). `CONFIG_KEY := "export_audio"` is declared and
  unused. Opened by `Editor.show_export_audio_dialog()`.
- `arranger/timeline/ClipContextMenu.gd` + `.tscn` — entries emit signals that `Timeline.gd`
  connects (`split_requested`). `Timeline.get_selected_clip_instances()`.
- `data/Track.gd` — `default_channel_id`. `data/Channel.gd` — `mute`, `solo`.
  `data/ClipInstance.gd` — `id`, `track`, `start_ticks`, `get_end_ticks()`, `clip`.

## Approach

**One render job per clip, queued by Godot.** Each clip file is an ordinary render job over the
instance's range with one extra instruction: play only this instance. Every job already starts
cold (devices reset, nothing before the start is played), which is the isolation REQ-004 asks
for between files. `RenderService` gains a batch queue that starts the next job when the
previous one reports done. The rejected alternative is a multi-range batch job inside the
engine: it saves the per-job setup cost but needs a second render loop with resets between
ranges, and progress, cancel and failure reporting per file would all be new protocol.

**Isolation by swapping mutes around each block.** With `job.solo_instance` set,
`Render::render_block` saves every clip instance's `muted` flag, sets it so that only the target
is unmuted, calls `process_audio`, and restores the flags, all under the block's state lock. The
live callback is silent while a render runs and takes the same lock, so it never sees the
swapped flags, and a mute command that arrives between blocks lands in the real state (the same
pattern as the loop-region suspension next to it). A selected muted clip plays because the swap
unmutes it. Nothing changes in `clip_audio.rs` or `clip_midi.rs`. The rejected alternative, an
`Option<ClipInstanceId>` on `EngineState` checked in the clip render, adds a branch and a string
compare to the audio callback's per-frame loop for a feature that only runs offline.

**Three taps.** Level 3 is the existing master output. Level 2 is the existing stem of the
track's channel. Level 1 ("Clip only") is a new *pre-device stem*: a `Tap` flagged
`pre_devices` copies the channel buffer between `process_audio` and `mix_and_output`. It has no
latency skip and Godot sends it with a zero tail.

**Per-file options as a second pass.** Normalize needs the peak of the whole file, and trimming
needs its first and last sounding frame, so both are applied after rendering: when any option is
on, taps write 32-bit float to the `.part` file, and a finalize pass (`render/post.rs`) reads it
once to measure and once to write the final file (downmix, trim, gain, target format) in chunks,
then renames. Memory use stays bounded for long exports. Without options the path is unchanged.

**Protocol.** `/render/start` keeps its arguments. Options follow the stem pairs as keyed
groups; a stem pair starts with an int and an option with a string, so the two are told apart
and an old UI's message parses as before. A new UI that enables no option sends no option, so
it still works with an older engine.

## Thread and ownership

| State | Owner thread | Reached from | Real-time safe |
|---|---|---|---|
| `RenderJob.solo_instance`, `RenderOutputs.pre_stems`, `RenderOutputs.post` | render worker (job is moved into it) | parsed on the main thread, sent through `AudioCommand::StartRender` | n/a (offline thread) |
| Saved mute flags (`Vec<bool>` scratch in `Render`) | render worker | filled and consumed inside one `render_block`, under the state lock | n/a; the audio callback outputs silence while `state.rendering` is set and cannot hold the lock at the same time |
| `ClipInstance.muted` during a solo block | `EngineState`, under its lock | swapped and restored within one lock hold by the render worker | the audio callback never observes the swapped value |
| Finalize pass buffers | render worker | file I/O with the state lock released | n/a |

No code that the audio callback runs is changed.

## Data and protocol changes

`/render/start` (Godot → engine), appended after the stem pairs, in any order, each at most once
except `pre_stem`:

| Group | Meaning |
|---|---|
| `"solo_instance" <track_id:i> <instance_id:s>` | Only this clip instance plays; it plays even if muted. Fails the job if the instance doesn't exist. |
| `"pre_stem" <channel_id:i> <path:s>` | Write this channel's audio before its devices, fader and pan. |
| `"normalize" <target_db:f>` | Scale each file so its sample peak is `target_db` dBFS (−24…0). Silent files are unchanged. |
| `"mono" <on:i>` | One channel, `(L + R) / 2`. |
| `"trim_silence" <on:i>` | Drop leading and trailing audio below −60 dBFS, keeping 1 ms before and 10 ms after. |

`/render/done` lists paths in the order master, stems, pre-stems. No new status.

Godot `RenderService.start(options)` new optional keys: `solo_instance`
(`{"track_id": int, "instance_id": String}`), `pre_stems` (Array of `{"channel_id", "path"}`),
`normalize_db` (float, absent = off), `mono` (bool), `trim_silence` (bool). New:
`start_batch(jobs: Array[Dictionary]) -> bool`, signals
`batch_progress(index: int, count: int, fraction: float)` and
`batch_finished(paths: PackedStringArray, error: String, failed_index: int)` (`error` is `""` on
success, `CANCELLED` on cancel; `paths` are the files completed). `is_running` stays true for
the whole batch; `cancel()` cancels the current job and drops the rest.

Config: `export_audio` (the existing unused `CONFIG_KEY`) stores the clip-mode choices (effects
level, folder, prefix, Normalize and target, Mono, Trim silence). Internal UI state.

## File-by-file change list

| File | Change |
|---|---|
| `Engine/src/audio/render/mod.rs` | `RenderJob.solo_instance: Option<(TrackId, ClipInstanceId)>`; `RenderOutputs.pre_stems: Vec<(ChannelId, PathBuf)>` and `post: PostOptions`; `paths()` appends pre-stems; `validate` counts pre-stems as outputs, checks the normalize range, rejects a duplicate path. `mod post;`. |
| `Engine/src/audio/render/post.rs` (new) | `PostOptions { normalize_db: Option<f32>, mono: bool, trim_silence: bool }` with `is_noop()`; `finalize(part: &Path, final_path: &Path, format: WavFormat, sample_rate: u32, options: &PostOptions, cancel: &AtomicBool) -> Result<PathBuf, String>`: measure pass, write pass, rename; removes its files on error or cancel. Constants for −60 dBFS, 1 ms, 10 ms. |
| `Engine/src/audio/render/wav.rs` | `WavOutput::create` takes a channel count (1 or 2); a small reader for the float `.part` file (hound `WavReader`; check its current API with Context7 before writing). A way to hand the unfinished `.part` to `finalize` without renaming. |
| `Engine/src/audio/render/worker.rs` | `Tap.pre_devices: bool`; `open_outputs` opens pre-stem taps (skip 0) and uses Float32 intermediates when `post` is not a no-op; `render_block`: mute swap around `process_audio` when `solo_instance` is set, copy pre-device taps before `mix_and_output`; `run`: call `post::finalize` per tap in place of `finish()` when options are set; `find_unready`: with `solo_instance`, wait only for that instance's clip; fail early when the instance is missing. |
| `Engine/src/osc/routes/render.rs` | `parse_render_start`: parse the option groups after the stems; clear errors for unknown keys and wrong arity. Update the doc comment. |
| `Engine/src/audio/command_worker/render.rs` | Check the hand-off between two jobs: `RenderDone` is sent from the worker thread just before it exits, so a `/render/start` sent in reply can arrive while `is_finished()` is still false. If so, make `start_render` wait briefly for a job that has already reported its outcome (join with a short bound) instead of rejecting. |
| `docs/subsystems/osc-protocol.md` | The option groups, the path order of `/render/done`, and the hand-off note. |
| `Godot/core/RenderService.gd` | New option keys in `start` / `validate`; `start_batch`, the queue, batch signals, `cancel` for a batch. |
| `Godot/export/ClipExportPlan.gd` (new) | `class_name ClipExportPlan`, static: `enum Level { CLIP_ONLY, TRACK, FULL }`; `file_names(instances, prefix) -> PackedStringArray` (REQ-008: `validate_filename`, timeline order, numbering and padding); `jobs(instances, folder, prefix, level, form: Dictionary) -> Array[Dictionary]`; `allows_clip_only(instances) -> bool`; `possibly_silent(instances, project, level) -> Array[ClipInstance]` (channel `mute`, or another channel soloed while this one is not); `existing(paths) -> PackedStringArray`. |
| `Godot/export/ExportAudioDialog.tscn`, `ExportAudioDialog.gd` | `%SourceOption` (Mix and stems / Selected clips); `%ClipSection` with `%EffectsOption`, `%PrefixEdit`, `%ClipInfo`; `%NormalizeCheck`, `%NormalizeSpin`, `%MonoCheck`, `%TrimCheck` (shown for both sources); `%ConfirmDialog` for the overwrite and possibly-silent prompts. In clip mode the range row, `%MasterCheck` and `%StemTree` are hidden, `%PathEdit` holds a folder and `%FileDialog` opens in directory mode, Until silent defaults on. `open_for(project, service, selection, clip_instances := [])`. Batch progress text "Rendering 2 of 4…". Settings saved under `CONFIG_KEY`. |
| `Godot/editor/Editor.gd` | `show_export_audio_dialog(clip_instances: Array[ClipInstance] = [])`: pass the given instances, or the arranger's selected clips, to `open_for`. |
| `Godot/arranger/timeline/ClipContextMenu.tscn`, `ClipContextMenu.gd` | `%ExportClips` button, `signal export_requested(instances)`. |
| `Godot/arranger/timeline/Timeline.gd` | Connect `export_requested` → `Sonara.editor.show_export_audio_dialog(instances)`. |
| `Godot/tests/test_clip_export_plan.gd` (new) | Names, jobs per level, clip-only availability, possibly-silent list. |
| `Godot/tests/test_render_service.gd` | Option arguments, batch order, cancel, failure, dialog clip mode (shallow). |
| `CHANGELOG.md` | Added: Export clips…, effects levels, Normalize / Mono / Trim silence for all exports. |
| `docs/subsystems/godot-architecture.md` | Export paragraph: batch queue and `ClipExportPlan`. |
| `CONTEXT.md` | Glossary: **Clip export**, **Pre-device stem**. |

## Migration and compatibility

No project format change. Old UI → new engine: `/render/start` without option groups parses as
before. New UI → old engine: works as long as no option is enabled; with an option the old
engine rejects the message with its stem-pair error, which the dialog shows as a failed export.

## Test plan

- **Unit (engine):** run from `Engine/` with `CARGO_BUILD_JOBS=2 cargo test <name>`:
  - `worker.rs`: `solo_instance_renders_only_that_instance` (two overlapping instances on one
    track; equals a project holding only the target), `solo_instance_plays_a_muted_instance`,
    `solo_leaves_instance_mutes_unchanged` (also after cancel), `solo_of_a_missing_instance_fails`,
    `pre_stem_is_the_clip_without_devices` (gain −6 dB, a gain-changing device on the channel),
    `track_stem_of_a_solo_matches_a_single_clip_project`, `clip_after_a_loud_clip_starts_silent`.
  - `post.rs`: `normalize_reaches_the_target`, `silent_file_is_not_normalized`,
    `mono_averages_the_channels`, `trim_silence_keeps_the_margins`,
    `options_combine_and_keep_the_bit_depth`, `finalize_cleans_up_on_cancel`.
  - `routes/render.rs`: `render_start_parses_option_groups`,
    `render_start_without_options_is_unchanged`, `render_start_rejects_unknown_option`.
  - `mod.rs`: extend `validation_rejects_bad_jobs` for pre-stems and the normalize range.
- **Godot:** `Godot/tests/run_all.sh clip_export_plan render_service` — `_test_file_names`
  (`sfx_Hit_Metal 01.wav` …, single name unnumbered, 120 clips padded to three digits),
  `_test_jobs_per_level`, `_test_clip_only_needs_audio_clips`, `_test_possibly_silent`,
  `_test_start_message_options`, `_test_batch_runs_in_order`,
  `_test_batch_cancel_keeps_finished`, `_test_batch_failure_reports_file`,
  `_test_dialog_clip_mode`.
- **Live:** slice a file (spec 060), select the pieces, Export clips… at each level; listen to
  the files; a clip through a long reverb with Until silent; Normalize, Mono and Trim silence on
  and check the files in an audio tool; cancel midway and check that finished files remain;
  export with a plugin instrument (MIDI clip) to confirm the per-job setup time is acceptable.

## Risks

| Risk | Mitigation |
|---|---|
| Job hand-off race rejects the second file ("render X is still running") | The `command_worker/render.rs` task; `_test_batch_runs_in_order` plus the live check with many short clips. |
| Per-job setup (plugin offline switch, reset, `wait_until_ready`) makes many small clips slow | Measure in the live check; if it is slow, a follow-up can keep plugins in offline mode across a batch. Not in this spec. |
| "Possibly silent" warning is wrong for route targets and send-only solo cases | It is a warning with a Continue button, worded as "may be silent"; the engine remains the source of truth. |
| Pre-device buffer includes other tracks sharing the channel | Only the target instance is unmuted, so nothing else is in the buffer. Live MIDI is drained per block already. |
| Plugins with their own lookahead make level 2 and 3 files start late or early | Existing latency skip per tap (`path_latency`); `render_trims_latency` covers it. |
| Trim silence removes an intentional lead-in | Off by default. |
| Integer formats clip after Normalize to 0 dBFS | Target defaults to −1 dBFS; scaling is computed on the float intermediate. |

## Open questions

None.
