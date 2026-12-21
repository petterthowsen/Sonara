# Audio View in the Clip Editor — Design

Implements [requirements.md](./requirements.md). Depends on spec 059 (`ClipSplitActions`,
`FadeLabel` helpers). Two deliverables that share one helper: the audio view (REQ-001–011) and
the reference audio layer (REQ-012–015). They can be implemented and merged separately.

## Context

All paths are under `Godot/`.

- `clip_editor/ClipEditor.gd` + `.tscn` — owns its own `GridHelper` (`grid_helper`, pushed to
  `midi_editor`, `ruler`, `clip_strip`). It never sets `grid_helper.tempo` / `tempo_map`, so
  tempo must come from the project. `_on_editor_clips_selected` → `_bind_pending_clips` →
  `_bind_clip_mode()` binds `selected_clips[-1]` with `midi_editor.bind_to_clip_instance()`,
  sets `bound_clip_instance`, and calls `_sync_clip_strip()`. There is no clip-type check, so an
  audio clip shows an empty piano roll. `_ruler_to_song_ticks` / `_song_to_ruler_ticks` convert
  between the clip-mode axis (clip-content ticks) and song ticks through
  `ClipInstance.clip_to_song_ticks` / `song_to_clip_ticks`. `_on_editor_playhead_moved` computes
  the clip-mode playhead tick (`_playing_instance_at`, `song_to_played_content_ticks`) and sets
  `midi_editor.playhead_ticks`. `_on_strip_context_menu_requested` opens the arranger's clip
  menu with `Timeline.open_clip_menu(instances, split_tick, anchor_rect, from_x, true)`.
  `Hotkeys.set_context(self, "clip_editor")`.
- Scene: `HSplit/MainPanel/VBox/EditorSplit` (VSplitContainer) holds `MidiEditor` and
  `LanePanes`. `BottomPanel/Toolbar` holds `ModeGroup`, `ToggleGroup`, `LanesGroup`,
  `ToolsGroup` (all note tools).
- `clip_editor/MidiEditor.gd` — a `ScrollContainer` (vertical) with `HBox/NoteArea` containing,
  back to front: `NoteLanes`, `GridRenderer`, `HScroll` (horizontal `ScrollContainer` with the
  `ContextNotesLayer` at child index 0 and the `NoteEditor`), `Playhead`, `Overlays`. It owns
  horizontal zoom and scroll: `target_pixels_per_beat`, `target_scroll_horizontal`,
  `_set_h_scroll()`, `set_horizontal_zoom()`, `_smooth_horizontal_zoom()`, and `_process` lerps
  the grid helper toward those targets every frame. Limits: `zoom_min_pixels_per_beat` (2) and
  `zoom_max_pixels_per_beat` (4096). Gestures in `_gui_input`: Shift+wheel zooms, Alt+wheel
  scrolls horizontally, middle-drag pans. `_process` feeds `context_layer.view_rect` each frame.
  `clip_editor/note_editor/ContextNotesLayer.gd` is the pattern for a single-`_draw` layer
  behind the notes in content coordinates.
- `clip_editor/ClipStrip.gd` — `bars()` returns `[{instance, start, end, lead_start}]` in strip
  ticks: the played range of the bound instance (or its loop region and lead-in).
- `support/waveform/WaveformView.gd` — `data`, `start_frame`, `frames_per_pixel`, `gain`,
  `reverse`, `channel_mode` (`SPLIT` / `MONO_SUM`), placeholder text while data is missing;
  draws only its visible slice; switches to raw samples below 64 frames per pixel.
- `arranger/timeline/clip/TimelineClip.gd` — `_update_waveform()` is the reference mapping:
  `frames_per_pixel = ppq / pixels_per_beat × frames_per_tick`,
  `start_frame = clip_offset × frames_per_tick`, with
  `AudioClipTiming.frames_per_tick(clip, start_ticks, tempo_map, tempo, ppq, source_rate)`.
  Fades: static `dragged_fades()`, `_draw_fade_curve()` (quarter sine, `FADE_CURVE_POINTS`),
  `fade_handle_rects()`, undo through `PropertyCommand(…, "set_fades", …).set_unpack_array()`.
- `arranger/timeline/Timeline.gd` — `_on_clip_open_in_editor_requested` returns early unless
  the clip is MIDI.
- Models: `Clip` (`type`, `ClipType.AUDIO`, `load_state` / `LoadState`, `audio_source.data`,
  signals `clip_modified`, `load_state_changed`, `waveform_ready`); `ClipInstance` (signals
  `position_changed`, `duration_changed`, `loop_changed`, `reverse_changed`, `gain_changed`,
  `fades_changed`, `instance_modified`, `clip_changed`); `Track` (`type`, `TrackType.AUDIO`,
  `clip_instances`, signals `clip_instance_added` / `clip_instance_removed`, `name_changed`);
  `Project` (`tracks`, `tempo`, `tempo_map`, `ppq`, signals `track_added` / `track_removed`).
- `history/ClipSplitActions.gd` (spec 059) — `split(instances, tick)`.
- `tests/test_clip_editor_performance.gd` — the scroll and zoom budget for the note editor.

## Approach

**A separate view, not a mode of the note editor.** `AudioClipView` is a new scene placed in
`EditorSplit` beside `MidiEditor`; `ClipEditor` shows one or the other. `MidiEditor` is 2500
lines of note logic with zoom, scroll and row layout woven through it, and an audio clip has no
rows, notes or vertical scroll. The rejected alternative, a waveform layer inside `MidiEditor`
with the note parts switched off, would thread `if audio` through its input, row and bind code
and make every later note-editor change responsible for not breaking audio.

The view has no `ScrollContainer`. It draws in viewport space straight from the shared
`grid_helper` (`scroll_position`, `pixels_per_beat`), the way `GridRenderer` does, and writes to
those two values for zoom and scroll. The ruler and the clip strip already follow the grid
helper, so they keep working unchanged. Because `MidiEditor._process` drives the same two values
toward its own targets, `MidiEditor` gets a `suspended` flag: while set it skips that part of
`_process`, and on resume it copies the grid helper's values into its targets.

Inside the view: one `WaveformView` (`SPLIT`) covering the visible part of the clip content,
one overlay Control that draws the grid lines, the dimmed ranges outside `clip_strip.bars()`,
the fade curves and handles and the playhead, and a centered message label for the loading and
missing-file states. Zoom uses the note editor's gestures and minimum, but its own maximum of
four pixels per source sample (the note editor's 4096 px per beat is about six frames per pixel
at 120 BPM and 48 kHz, short of REQ-005); `ClipEditor` clamps the zoom back to the note
editor's maximum when it leaves the audio view. On bind, the view frames the played part to the
view width.

**Shared mapping helper.** `AudioClipTiming.waveform_params(inst, project, pixels_per_beat)`
returns `{start_frame, frames_per_pixel}` with the arranger's formula. The audio view and the
reference layer both use it, and its test pins it to `TimelineClip`'s values (REQ-003, REQ-004).

**Editing.** Split: a new hotkey action `clip_editor_split_at_playhead` (default `S`, context
`clip_editor`) that `ClipEditor` handles only while the audio view is shown, calling
`ClipSplitActions.split([bound_clip_instance], Sonara.editor.playhead_ticks)`. The original
instance is shortened into the left piece, so the editor stays bound to it without rebinding;
the arranger selection is left alone, because changing it would rebind the editor. Fades: the
overlay hit-tests two handles and drags with `TimelineClip.dragged_fades()`, the same limits and
the same undo command as the arranger. The quarter-sine curve points move into a static
`FadeLabel.curve_points()` used by both. Fade handles are shown for non-looped instances only:
fades are measured on the timeline, and a looped instance's timeline does not map to one stretch
of the content axis. Right-click opens the arranger's clip menu as the clip strip does.

**Reference audio.** `ReferenceAudioLayer` is a Control inserted in `MidiEditor`'s `HScroll` at
child index 0 (below the `ContextNotesLayer`), in content coordinates, so scrolling moves it for
free. It holds one dimmed `MONO_SUM` `WaveformView` per audio clip instance of the reference
track, positioned and scaled on `grid_helper.scale_changed` and on model changes, never on
scroll (REQ-015). In track mode x is the instance's song tick; in clip mode it is
`bound_clip_instance.song_to_clip_ticks(inst.start_ticks)`. The row backgrounds (`NoteLanes`)
are behind `HScroll` and opaque, so the layer sits above them and below notes; "behind the grid
lines" is met by drawing the layer dimmed below the `GridRenderer` in z-order (give it a
negative `z_index` relative to the grid, or move the `GridRenderer` above `HScroll` content if
z-order within `NoteArea` does not allow it; decide by looking at the result). The layer spans
the *visible* height of the note area: `MidiEditor` sets its y and height when the vertical
scroll or size changes (one Control, not per clip). A looped reference instance draws its first
pass only. The picker is an `OptionButton` in the toolbar; the choice is a `Track` reference
held by `ClipEditor`, cleared on `Project.track_removed` and when another project loads.

**Track mode (REQ-016).** Added after the live check. The track list lists audio tracks
(`Track.is_clip_editor_track`). `ClipEditor` shows the view of the focus track
(`_sync_track_mode_view` on `MidiEditor.focus_track_changed`): the note editor for an instrument
track, the audio view for an audio track. `MidiEditor` stays bound in track mode while the audio
view is shown, only suspended and hidden, and binds no note editor to an audio track, so switching
back costs nothing. The view gets a track mode (`AudioClipView.bind_track`) on the song axis; its
waveforms come from a `ReferenceAudioLayer` inside the view (`%TrackLayer`), so the layout,
pooling and culling are the reference layer's, with three switches: full opacity and stereo
lanes, every loop pass (`layout(..., repeats = true)`), and `viewport_space`. In viewport space
the layer does not scroll; on each scroll it places only the views near the screen in view
coordinates, clipped to the view, like the clip-mode waveform. That costs a few property sets per
scroll but no layout, and it is needed because the audio view zooms to samples, where a view's
position and width in content pixels (tens of millions) lose whole pixels in a float. Fades,
split and the menu act on the instance under the pointer or the playhead
(`fade_hit`, `ClipSplitActions.targets`, `AudioClipView.instance_at`). Entering track mode from
an audio clip keeps the zoom and moves the scroll by the instance's content origin, so the clip
stays put on screen. The value and automation panes stay hidden: showing the focus track's
automation would need the automation pane to bind without `MidiEditor` as its axis source (it
reads the note area's scroll, width and key column today) and a lane layout under a view that has
no vertical scroll; left for later.

**Axis under the ruler.** The ruler and clip strip sit right of the header with the mode toggle
(`MainHeader`, at least 100 px). The note editor has its key column below that header; the audio
view sits in `%AudioPane` with `%AudioGutter`, a Panel styled like the header that
`ClipEditor._sync_audio_gutter` keeps as wide as `MainHeader`. The view's x 0 is then the ruler's
left edge and the ruler offset is 0 (before, the view spanned the whole width and the first
~100 px of the ruler and the strip were hidden behind the header).

## Thread and ownership

No engine change. Everything is on the Godot main thread. `WaveformView` loads peak data and
raw sample windows asynchronously through existing code.

## Data and protocol changes

- OSC: none new. `WaveformView` already requests raw samples (`/audiofile/samples`) at high
  zoom.
- Hotkey: `{ "id": "clip_editor_split_at_playhead", "label": "Split audio clip at playhead",
  "group": "Clip Editor", "context": "clip_editor", "defaults": ["S"] }`.
- Persisted: none. The reference track is not saved.

## File-by-file change list

| File | Change |
|---|---|
| `Godot/data/AudioClipTiming.gd` | `static func waveform_params(inst: ClipInstance, project: Project, pixels_per_beat: float) -> Dictionary` (`start_frame`, `frames_per_pixel`, `frames_per_tick`); empty when the clip has no ready peak data. |
| `Godot/arranger/timeline/clip/FadeLabel.gd`, `TimelineClip.gd` | `FadeLabel.curve_points(x0, x1, rising, top, bottom) -> PackedVector2Array`; `TimelineClip._draw_fade_curve` uses it (no visual change). |
| `Godot/clip_editor/audio/AudioClipView.tscn` + `AudioClipView.gd` (new) | `class_name AudioClipView extends Control`. Children by `%UniqueName`: `%Waveform` (`WaveformView`), `%Overlay`, `%Message` (Label). API: `grid_helper`, `bind(inst: ClipInstance, project: Project)`, `unbind()`, `playhead_ticks`, `dim_ranges` (from `clip_strip.bars()`), `frame_played_part()`. Signals: `seek_requested(content_tick: int)`, `context_menu_requested(content_tick: int, global_pos: Vector2)`. Input: Shift+wheel zoom anchored at the mouse, wheel and Alt+wheel horizontal scroll, middle-drag pan, left click seek, fade handle drag, right click menu. Watches the instance and clip signals listed in Context and `grid_helper.changed`. |
| `Godot/clip_editor/audio/AudioClipOverlay.gd` (new) | The overlay's single `_draw`: grid lines (`grid_helper.get_visible_grid_lines`), dimmed ranges, fade curves and handles, playhead line. Static `handle_rects(...)` for hit tests. |
| `Godot/clip_editor/MidiEditor.gd` | `var suspended: bool` with the `_process` guard and target re-sync on resume. `set_reference_layer(layer)`: adds it at `HScroll` child index 0 and keeps its y and height on the visible area. |
| `Godot/clip_editor/ClipEditor.tscn` | `AudioClipView` instance in `EditorSplit` (hidden by default); `ReferenceGroup` with `%ReferenceAudioOption` in `BottomPanel/Toolbar`. |
| `Godot/clip_editor/ClipEditor.gd` | `_bind_clip_mode`: for an audio clip call `_show_audio_view(inst)` (unbind and suspend `midi_editor`, hide it, `LanePanes` and the note toolbar groups, bind the view) else `_show_note_editor()` (the reverse, clamp zoom to the note editor's maximum). `_on_editor_playhead_moved` also sets the view's `playhead_ticks`. Handle `seek_requested` (grid snap, `_ruler_to_song_ticks`, `Sonara.editor.set_playhead`), `context_menu_requested` (as `_on_strip_context_menu_requested`), the split hotkey, unbind paths, and feeding `dim_ranges` when the strip changes. Reference audio: populate the picker from `Project.tracks` with `TrackType.AUDIO`, keep it current on `track_added` / `track_removed` / `name_changed`, own the `ReferenceAudioLayer`, hide the picker in the audio view. Audit the other `midi_editor.` uses for the unbound state (the same state as "no clip selected"). |
| `Godot/clip_editor/audio/ReferenceAudioLayer.gd` (new) | `class_name ReferenceAudioLayer extends Control`, `mouse_filter = IGNORE`. `set_reference(track: Track, project: Project)`, `set_axis(track_mode: bool, bound: ClipInstance)`, `grid_helper`. Pools `WaveformView`s; static `layout(instances, project, pixels_per_beat, ppq, origin_tick) -> Array[Dictionary]` (x, width, start_frame, frames_per_pixel, reverse, gain) so the placement is testable without nodes. Rebuilds on `clip_instance_added` / `removed`, instance `instance_modified`, clip `waveform_ready`, `grid_helper.scale_changed`. |
| `Godot/input/HotkeyActions.gd` | The `clip_editor_split_at_playhead` action. |
| `Godot/arranger/timeline/Timeline.gd` | `_on_clip_open_in_editor_requested`: audio clips select and call `Sonara.editor.show_clip_editor()` (no `pending_focus_tick`, which is note-editor state). |
| `Godot/tests/test_audio_clip_timing.gd` | `waveform_params` equals `TimelineClip`'s mapping for each stretch mode and a non-zero offset. |
| `Godot/tests/test_audio_clip_view.gd` (new) | Shallow: view shown for audio and hidden for MIDI, note controls hidden, model changes reach the view, seek, split keeps the binding, fade drag commits one undo step, menu request, loading and missing states. |
| `Godot/tests/test_reference_audio.gd` (new) | `ReferenceAudioLayer.layout` in clip and track mode, follows a moved instance, cleared on track removal, picker contents, clicks still reach the note editor. |
| `Godot/tests/test_clip_editor_performance.gd` | A case with a 200-clip reference track inside the existing budget. |
| Track mode (REQ-016) | `Track.is_clip_editor_track`; `ClipEditorTrackList` lists audio tracks; `MidiEditor._sync_track_views` binds no note editor to an audio track; `ReferenceAudioLayer`: `use_in_audio_view()`, `loop_repeats`, `viewport_space`, `laid_out`, `frames_per_tick` in `layout`; `AudioClipView`: `bind_track`, `%TrackLayer`, per-instance fades, `instance_at`, `scroll_to_song_tick`; `AudioClipOverlay`: instance edges and states; `ClipEditor`: `_sync_track_mode_view`, `_show_track_audio_view`, `audio_split_targets`, `audio_clip_for_clip_mode`, track-mode menu; `ClipEditor.tscn`: `%AudioPane` with `%AudioGutter`. Tests in `test_audio_clip_view`, `test_reference_audio`, `test_clip_editor_track_list`. |
| `CHANGELOG.md` | Added: audio clips open in the clip editor; Reference audio behind notes. Changed: selecting an audio clip no longer shows an empty piano roll. |
| `docs/subsystems/godot-architecture.md` | Clip Editor section: the audio view, `MidiEditor.suspended`, the reference layer and its no-work-on-scroll rule. |
| `CONTEXT.md` | Glossary: **Clip editor**, **Note editor**, **Audio view**, **Clip strip**, **Reference audio**. |

## Migration and compatibility

Nothing is persisted. Projects load unchanged.

## Test plan

- **Godot:** `Godot/tests/run_all.sh audio_clip_timing` — `_test_waveform_params_match_timeline_clip`.
- **Godot:** `Godot/tests/run_all.sh audio_clip_view` — `_test_audio_clip_shows_audio_view`,
  `_test_midi_clip_restores_note_editor`, `_test_note_controls_hidden`,
  `_test_view_follows_instance` (reverse, gain, offset), `_test_click_seeks_song_position`,
  `_test_split_keeps_left_piece_bound`, `_test_fade_drag_is_one_undo_step`,
  `_test_right_click_requests_menu`, `_test_loading_and_missing_states`. Shallow: assert view
  properties and model values, not pixels.
- **Godot:** `Godot/tests/run_all.sh reference_audio clip_editor_performance`.
- **Regression:** `Godot/tests/run_all.sh clip_editor clip_strip midi_editor multi_track
  value_lane harmony` (every suite that instantiates `ClipEditor`), then the full run.
- **Live:** double-click an audio clip; compare the view with the arranger clip; zoom to samples
  on a transient; play and watch the playhead cross it when heard; click, S; drag both fades;
  right-click → Reverse, Normalize, Slice…; select a MIDI clip and back; in a MIDI clip pick a
  reference track in clip mode and in track mode and line a note up with a hit; scroll and zoom
  with a long reference track; check a 10-minute file.

## Risks

| Risk | Mitigation |
|---|---|
| `MidiEditor` keeps driving zoom and scroll while hidden | The `suspended` flag; `_test_midi_clip_restores_note_editor` asserts zoom and scroll survive a round trip. |
| The ruler or grid misbehaves at the audio view's very high zoom (hundreds of thousands of pixels per beat) | Check `GridHelper.get_visible_grid_lines` and the ruler live at sample zoom; if they break, cap the zoom at one pixel per sample and note it in the spec. |
| Code in `ClipEditor` that assumes a bound `midi_editor` in clip mode | The unbound state already exists (no selection); the regression suites above plus the audit task. |
| Tempo changes under a Raw clip draw slightly off | Same linear mapping as the arranger (out of scope in the requirements). |
| 200 `WaveformView`s in the reference layer cost frame time | They draw only their visible slice; the performance test decides. If it fails, build views only for instances near the visible range, re-evaluated on a coarse scroll step. |
| Reference waveform makes notes hard to read | Dimmed, single colour, behind the grid; tune the alpha in the live check. |
| `S` in the clip editor conflicts with a note-editor action | No note action uses `S` today; the hotkey registry test covers the new action. |

## Open questions

None.
