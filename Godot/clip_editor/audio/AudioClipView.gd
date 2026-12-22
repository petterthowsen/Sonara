## AudioClipView.gd
## The clip editor's audio view (spec 062): the bound audio instance's source file on the clip
## editor's time axis (clip-content ticks, the same axis as the ruler and the clip strip), shown
## in place of the note editor. No ScrollContainer: it draws in viewport space straight from the
## shared GridHelper (`scroll_position`, `pixels_per_beat`), the way GridRenderer does, and writes
## those two values for zoom and scroll. One WaveformView covers the visible part of the content;
## the overlay draws grid lines, the dimmed ranges outside the played part, the fades and the
## playhead.
##
## Track mode (REQ-016, `bind_track`): the axis is song ticks and the view shows every audio
## instance of a track at its song position, through a ReferenceAudioLayer (`%TrackLayer`, the
## same layout, pooling and culling as the reference audio behind notes). Fades are editable on
## every unlooped instance on screen; nothing is dimmed.
##
## Input: Shift+wheel zooms at the mouse, wheel and Alt+wheel scroll horizontally, middle drag
## pans (Shift: zooms), a left click seeks, the fade handles drag, a right click asks for the clip
## menu. UI only: edits go through the instance's setters and the undo history, seeking and the
## menu through the owner (ClipEditor).
class_name AudioClipView extends Control

## A left click at axis tick `content_tick` (clip-content ticks; song ticks in track mode), not
## snapped.
signal seek_requested(content_tick: int)
## A right click at axis tick `content_tick` (not snapped), at `global_pos`.
signal context_menu_requested(content_tick: int, global_pos: Vector2)
## The Split at Playhead hotkey was pressed while the view had focus.
signal split_requested

## Most zoom: this many pixels per source sample (REQ-005).
const MAX_PIXELS_PER_SAMPLE := 4.0
## Most zoom when no peak data is known yet (the note editor's).
const FALLBACK_MAX_PIXELS_PER_BEAT := 4096.0
## Share of the view width left free on each side when the played part is framed.
const FRAME_MARGIN := 0.05
## Fade handle square size and the extra pixels around it that still grab it.
const FADE_HANDLE_SIZE := 9.0
const FADE_HANDLE_GRAB := 2.0
const SPLIT_ACTION := "clip_editor_split_at_playhead"
## Track mode: bars of room after the track's last clip when scrolling (the note editor's
## `extra_width_bars`).
const TRACK_EXTRA_BARS := 4

@onready var waveform: WaveformView = %Waveform
@onready var overlay: Control = %Overlay
@onready var message: Label = %Message
## Track mode's waveforms. Untyped: the class_name may not be in the script cache yet.
@onready var track_layer = %TrackLayer

## The clip editor's grid helper, shared with the ruler and the clip strip.
var grid_helper: GridHelper = null:
	set(gh):
		if grid_helper == gh:
			return
		if grid_helper and grid_helper.changed.is_connected(_on_grid_changed):
			grid_helper.changed.disconnect(_on_grid_changed)
		grid_helper = gh
		if grid_helper:
			grid_helper.changed.connect(_on_grid_changed)
		if track_layer:
			track_layer.grid_helper = gh
		_on_grid_changed()

## Least zoom, the note editor's (`MidiEditor.zoom_min_pixels_per_beat`).
var zoom_min_pixels_per_beat: float = 2.0
## Pixels per wheel step of horizontal scrolling.
var scroll_speed_h: float = 50.0
## Zoom factor per wheel step; follows the shared scroll-zoom sensitivity setting.
var zoom_sensitivity_h: float = 1.6
## Zoom factor per pixel of Shift+middle drag (the note editor's `pan_zoom_sensitivity`).
var pan_zoom_sensitivity: float = 0.5
## Wheel zoom smoothing, like the note editor's `scroll_smoothing`; 0 zooms in one step.
var smoothing: float = 0.41

## The bound instance and its project (tempo, tempo map, ppq).
var instance: ClipInstance = null
var project: Project = null
## Track mode: the track whose audio instances are shown on the song-tick axis (instance is null).
var track: Track = null
var track_mode := false

## Axis tick of the playhead (clip-content ticks; song ticks in track mode), or -1 for none.
var playhead_ticks: int = -1:
	set(v):
		if playhead_ticks == v:
			return
		playhead_ticks = v
		_redraw_overlay()

## Content-tick ranges drawn dimmed: everything outside the played part (see set_played_ranges).
var dim_ranges: Array[Vector2i] = []

## "none", "loading", "missing" or "ready": what the view shows (REQ-007). Track mode: "ready",
## or "empty" when the track has no audio clip.
var state: String = "none"

## The mapping at the current zoom: AudioClipTiming.waveform_params, empty until data is ready.
var params: Dictionary = {}

var _played: Array[Vector2i] = []
var _clip: Clip = null
var _frame_pending := false
## Wheel zoom animation: target zoom and the content beat kept under `_anchor_x`.
var _target_ppb := 0.0
var _anchor_beat := 0.0
var _anchor_x := 0.0
var _zooming := false
## Middle-drag pan state.
var _panning := false
var _pan_start_mouse := Vector2.ZERO
var _pan_start_scroll := 0.0
var _pan_start_ppb := 0.0
## Fade drag: "in" / "out" while dragging, the instance dragged, the fades at the press and the
## press x.
var fade_drag: String = ""
var fade_instance: ClipInstance = null
var _fade_drag_start: Array = []
var _fade_drag_press_x := 0.0
var _fade_hover: String = ""
var _fade_hover_instance: ClipInstance = null
var _fade_tooltip: ValueTooltip = null
## The track whose clip_instance_added / removed the view follows (track mode).
var _watched_track: Track = null
## Track mode: where the track's last clip ends, kept on model changes (not looked up per scroll).
var _track_end_ticks := 0


func _ready() -> void:
	focus_mode = Control.FOCUS_CLICK
	clip_contents = true
	resized.connect(_on_resized)
	if not Engine.is_editor_hint():
		_update_zoom_sensitivity()
		Settings.setting_changed.connect(_on_setting_changed)
	if overlay:
		overlay.set("view", self)
	if track_layer:
		track_layer.use_in_audio_view()
		track_layer.visible = false
		track_layer.grid_helper = grid_helper
		track_layer.laid_out.connect(_on_track_laid_out)
	_force_split()
	refresh()


func _exit_tree() -> void:
	if not Engine.is_editor_hint() and Settings.setting_changed.is_connected(_on_setting_changed):
		Settings.setting_changed.disconnect(_on_setting_changed)


# ---------------------------------------------------------------------------
# Binding
# ---------------------------------------------------------------------------

## Show `inst` (an audio instance) of `p`. Frames the played part once the view has a size.
func bind(inst: ClipInstance, p: Project) -> void:
	_leave_track_mode()
	if inst != instance:
		_unwatch_instance()
		instance = inst
		_watch_instance()
		_frame_pending = true
		_cancel_fade_drag()
	_watch_tempo_map(p.tempo_map if p else null)
	project = p
	_watch_clip()
	refresh()


var _tempo_map: TempoMap = null


## A Raw clip maps through the project tempo at its start (the project tempo itself comes from
## ClipEditor, which owns the Editor's tempo signal).
func _watch_tempo_map(m: TempoMap) -> void:
	if m == _tempo_map:
		return
	if _tempo_map != null and _tempo_map.changed.is_connected(refresh):
		_tempo_map.changed.disconnect(refresh)
	_tempo_map = m
	if _tempo_map != null:
		_tempo_map.changed.connect(refresh)


## Track mode: show every audio instance of `t` at its song position (REQ-016). The zoom and
## scroll are left as they are; the owner scrolls (see `scroll_to_song_tick`).
func bind_track(t: Track, p: Project) -> void:
	_cancel_fade_drag()
	if not track_mode or instance != null:
		_unwatch_instance()
		_watch_clip_of(null)
		instance = null
		_played.clear()
		dim_ranges.clear()
		_frame_pending = false
	track_mode = true
	track = t
	project = p
	_watch_tempo_map(p.tempo_map if p else null)
	_watch_track(t)
	if track_layer:
		track_layer.visible = true
		track_layer.set_band(0.0, size.y)
		track_layer.set_reference(t, p)
		track_layer.set_axis(true, null)
	refresh()


## Back from track mode: no track, the layer empty and hidden.
func _leave_track_mode() -> void:
	if not track_mode:
		return
	_cancel_fade_drag()
	track_mode = false
	track = null
	_watch_track(null)
	if track_layer:
		track_layer.set_reference(null, null)
		track_layer.visible = false


func _watch_track(t: Track) -> void:
	if t == _watched_track:
		return
	if _watched_track != null and is_instance_valid(_watched_track):
		if _watched_track.clip_instance_added.is_connected(_on_track_instances_changed):
			_watched_track.clip_instance_added.disconnect(_on_track_instances_changed)
			_watched_track.clip_instance_removed.disconnect(_on_track_instances_changed)
	_watched_track = t
	if t != null:
		t.clip_instance_added.connect(_on_track_instances_changed)
		t.clip_instance_removed.connect(_on_track_instances_changed)


func _on_track_instances_changed(inst: ClipInstance) -> void:
	if inst == fade_instance and fade_drag != "" and not track.clip_instances.has(inst):
		_cancel_fade_drag()
	if inst == _fade_hover_instance:
		_fade_hover = ""
		_fade_hover_instance = null
	refresh()


func _on_track_laid_out() -> void:
	_update_track_end()
	_redraw_overlay()


func _update_track_end() -> void:
	_track_end_ticks = 0
	if track != null:
		for inst in track.clip_instances:
			if inst != null:
				_track_end_ticks = maxi(_track_end_ticks, inst.get_end_ticks())


func unbind() -> void:
	_leave_track_mode()
	_cancel_fade_drag()
	_unwatch_instance()
	_watch_clip_of(null)
	_watch_tempo_map(null)
	instance = null
	project = null
	_played.clear()
	dim_ranges.clear()
	playhead_ticks = -1
	_frame_pending = false
	refresh()


func _watch_instance() -> void:
	if instance == null:
		return
	instance.instance_modified.connect(refresh)
	instance.clip_changed.connect(_on_instance_clip_changed)


func _unwatch_instance() -> void:
	if instance == null or not is_instance_valid(instance):
		return
	if instance.instance_modified.is_connected(refresh):
		instance.instance_modified.disconnect(refresh)
	if instance.clip_changed.is_connected(_on_instance_clip_changed):
		instance.clip_changed.disconnect(_on_instance_clip_changed)


func _on_instance_clip_changed(_new_clip: Clip) -> void:
	_watch_clip()
	refresh()


func _watch_clip() -> void:
	_watch_clip_of(instance.clip if instance else null)


## Follow the clip's stretch mode and tempo (clip_modified), its peak data and its load state.
func _watch_clip_of(c: Clip) -> void:
	if c == _clip:
		return
	if _clip != null and is_instance_valid(_clip):
		for pair in _clip_signals(_clip):
			if (pair[0] as Signal).is_connected(pair[1]):
				(pair[0] as Signal).disconnect(pair[1])
	_clip = c
	if _clip != null:
		for pair in _clip_signals(_clip):
			(pair[0] as Signal).connect(pair[1])


func _clip_signals(c: Clip) -> Array:
	return [[c.clip_modified, refresh], [c.waveform_ready, _on_clip_event],
			[c.load_state_changed, _on_clip_event]]


func _on_clip_event(_a = null, _b = null) -> void:
	refresh()


## The parts of the content the instance plays, in content ticks; everything else is dimmed.
## ClipEditor feeds them from `ClipStrip.bars()` (`played_ranges_from_bars`). Clip mode only.
func set_played_ranges(ranges: Array[Vector2i]) -> void:
	if track_mode:
		return
	_played = ranges.duplicate()
	dim_ranges = dim_ranges_for(_played)
	_redraw_overlay()


## The played ranges of the clip strip's bars: `[lead_start or start, end)` per bar.
static func played_ranges_from_bars(bars: Array[Dictionary]) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for bar in bars:
		var start: int = bar["start"]
		if int(bar.get("lead_start", -1)) >= 0:
			start = mini(start, int(bar["lead_start"]))
		out.append(Vector2i(start, int(bar["end"])))
	return out


## The complement of `played` (sorted, possibly overlapping ranges) on the whole content axis.
static func dim_ranges_for(played: Array[Vector2i]) -> Array[Vector2i]:
	var sorted := played.duplicate()
	sorted.sort_custom(func(a: Vector2i, b: Vector2i): return a.x < b.x)
	var out: Array[Vector2i] = []
	var from := -(1 << 40)
	for r in sorted:
		if r.x > from:
			out.append(Vector2i(from, r.x))
		from = maxi(from, r.y)
	out.append(Vector2i(from, 1 << 40))
	return out


# ---------------------------------------------------------------------------
# Model -> view
# ---------------------------------------------------------------------------

## Re-read the instance and clip (reverse, gain, offset, stretch, data, load state) and redraw.
func refresh() -> void:
	if not is_node_ready():
		return
	if track_mode:
		_refresh_track()
		return
	var clip: Clip = instance.clip if instance else null
	var is_audio := clip != null and clip.type == Clip.ClipType.AUDIO
	if not is_audio:
		state = "none"
		waveform.data = null
		waveform.visible = false
		message.text = ""
		message.visible = false
		params = {}
		_redraw_overlay()
		return
	waveform.reverse = instance.reverse_enabled
	waveform.gain = instance.gain_linear()
	waveform.color = Utils.display_color(instance.track.color) if instance.track else instance.get_effective_color()
	var data: WaveformData = clip.audio_source.data if clip.audio_source else null
	waveform.data = data
	if clip.load_state == Clip.LoadState.FAILED:
		state = "missing"
		var detail := clip.audio_file_path.get_file() if not clip.audio_file_path.is_empty() else ""
		message.text = "Audio file missing" + ("\n" + detail if detail != "" else "")
	elif data == null or not data.is_ready():
		state = "loading"
		message.text = "Loading waveform…"
	else:
		state = "ready"
		message.text = ""
	message.visible = state != "ready"
	waveform.visible = state == "ready"
	_relayout()


## Track mode: the layer draws the waveforms; the view only says when there is nothing to draw.
func _refresh_track() -> void:
	waveform.data = null
	waveform.visible = false
	params = {}
	var any := false
	if track != null:
		for inst in track.clip_instances:
			if inst != null and inst.clip != null and inst.clip.type == Clip.ClipType.AUDIO:
				any = true
				break
	_update_track_end()
	state = "ready" if any else "empty"
	message.text = "" if any else "No audio clips on this track"
	message.visible = not any
	if track_layer:
		track_layer.queue_rebuild()  # the tempo may have changed (ClipEditor calls refresh then)
	_redraw_overlay()


func _on_grid_changed() -> void:
	_relayout()


func _on_resized() -> void:
	if track_layer:
		track_layer.set_band(0.0, size.y)
	_relayout()


## Place the waveform over the visible part of the content for the current zoom and scroll.
func _relayout() -> void:
	if not is_node_ready():
		return
	if track_mode:
		_redraw_overlay()
		return
	params = {}
	if state == "ready" and grid_helper and project:
		params = AudioClipTiming.waveform_params(instance, project, grid_helper.pixels_per_beat)
	if params.is_empty():
		waveform.visible = false
		_redraw_overlay()
		return
	var fpp: float = params.frames_per_pixel
	var x0 := clampf(tick_to_x(0.0), 0.0, size.x)
	var x1 := clampf(tick_to_x(content_end_ticks()), x0, size.x)
	waveform.visible = x1 > x0
	waveform.position = Vector2(x0, 0.0)
	waveform.size = Vector2(x1 - x0, size.y)
	waveform.frames_per_pixel = fpp
	# Frame at view x: (scroll + x) pixels into the content, `fpp` frames each.
	waveform.start_frame = (grid_helper.scroll_position + x0) * fpp
	_redraw_overlay()


func _redraw_overlay() -> void:
	if overlay:
		overlay.queue_redraw()


func _process(delta: float) -> void:
	if not is_visible_in_tree() or grid_helper == null:
		return
	if _frame_pending and size.x > 0.0 and instance != null:
		_frame_pending = false
		frame_played_part()
	if _zooming:
		var f := 1.0 - pow(smoothing, delta * 60.0) if smoothing > 0.0 else 1.0
		var ppb := lerpf(grid_helper.pixels_per_beat, _target_ppb, f)
		if absf(ppb - _target_ppb) < 0.01:
			ppb = _target_ppb
			_zooming = false
		_apply_zoom(ppb, _anchor_beat, _anchor_x)


# ---------------------------------------------------------------------------
# Axis
# ---------------------------------------------------------------------------

## View x of axis tick `tick` (clip-content ticks; song ticks in track mode), fractional allowed.
func tick_to_x(tick: float) -> float:
	if grid_helper == null:
		return 0.0
	return tick / float(grid_helper.ppq) * grid_helper.pixels_per_beat - grid_helper.scroll_position


## Axis tick at view x (fractional).
func x_to_tick(x: float) -> float:
	if grid_helper == null or grid_helper.pixels_per_beat <= 0.0:
		return 0.0
	return (x + grid_helper.scroll_position) / grid_helper.pixels_per_beat * float(grid_helper.ppq)


## End of the content in ticks: the whole file at the current mapping, else the clip's length.
## Track mode: the end of the track's last clip plus TRACK_EXTRA_BARS.
func content_end_ticks() -> float:
	if track_mode:
		var bar := grid_helper.get_ticks_per_bar() if grid_helper else 3840
		return float(_track_end_ticks + TRACK_EXTRA_BARS * bar)
	if instance == null:
		return 0.0
	var fpt: float = params.get("frames_per_tick", 0.0)
	var data: WaveformData = waveform.data if waveform else null
	if fpt > 0.0 and data != null and data.is_ready():
		return float(data.frames) / fpt
	return float(instance.content_end_ticks())


# ---------------------------------------------------------------------------
# Zoom and scroll (REQ-005)
# ---------------------------------------------------------------------------

## Most pixels per beat: MAX_PIXELS_PER_SAMPLE per source frame. Track mode: of the instance
## that allows the most (the highest frames per tick on the track).
func max_pixels_per_beat() -> float:
	var fpt: float = params.get("frames_per_tick", 0.0)
	if track_mode and track_layer:
		fpt = track_max_frames_per_tick(track_layer.entries)
	if fpt <= 0.0 or grid_helper == null:
		return FALLBACK_MAX_PIXELS_PER_BEAT
	return maxf(FALLBACK_MAX_PIXELS_PER_BEAT, MAX_PIXELS_PER_SAMPLE * fpt * float(grid_helper.ppq))


## The highest frames per tick among layout entries (0 when there are none).
static func track_max_frames_per_tick(entries: Array) -> float:
	var fpt := 0.0
	for e: Dictionary in entries:
		fpt = maxf(fpt, float(e.get("frames_per_tick", 0.0)))
	return fpt


## Scroll so song tick `song_tick` sits a little in from the left edge (track mode).
func scroll_to_song_tick(song_tick: int) -> void:
	if grid_helper == null:
		return
	_zooming = false
	set_scroll(float(song_tick) / float(grid_helper.ppq) * grid_helper.pixels_per_beat - size.x * FRAME_MARGIN)


## Scroll so song tick `song_tick` is in the middle of the view (track mode).
func center_on_song_tick(song_tick: int) -> void:
	if grid_helper == null:
		return
	_zooming = false
	set_scroll(float(song_tick) / float(grid_helper.ppq) * grid_helper.pixels_per_beat - size.x * 0.5)


func _max_scroll() -> float:
	if grid_helper == null:
		return 0.0
	var end_px := content_end_ticks() / float(grid_helper.ppq) * grid_helper.pixels_per_beat
	return maxf(0.0, end_px - size.x * 0.5)


func set_scroll(px: float) -> void:
	if grid_helper:
		grid_helper.scroll_position = clampf(px, 0.0, maxf(_max_scroll(), 0.0))


## Zoom by `factor` keeping the content under view x `anchor_x` in place.
func zoom_at(factor: float, anchor_x: float) -> void:
	if grid_helper == null:
		return
	var base := _target_ppb if _zooming else grid_helper.pixels_per_beat
	var new_ppb := clampf(base * factor, zoom_min_pixels_per_beat, max_pixels_per_beat())
	if is_equal_approx(new_ppb, base):
		return
	if not _zooming or absf(_anchor_x - anchor_x) > 1.0:
		_anchor_beat = (grid_helper.scroll_position + anchor_x) / grid_helper.pixels_per_beat
		_anchor_x = anchor_x
	_target_ppb = new_ppb
	if smoothing <= 0.0:
		_zooming = false
		_apply_zoom(new_ppb, _anchor_beat, _anchor_x)
	else:
		_zooming = true


func _apply_zoom(ppb: float, anchor_beat: float, anchor_x: float) -> void:
	grid_helper.pixels_per_beat = ppb
	set_scroll(anchor_beat * ppb - anchor_x)


## Fit the played part (or the whole content) to the view width, with a small margin.
func frame_played_part() -> void:
	if grid_helper == null or size.x <= 0.0 or instance == null or track_mode:
		return
	var r := Vector2i(instance.clip_offset, instance.clip_offset + instance.duration_ticks)
	if not _played.is_empty():
		r = _played[0]
		for p in _played:
			r = Vector2i(mini(r.x, p.x), maxi(r.y, p.y))
	var beats := maxf(float(r.y - r.x) / float(grid_helper.ppq), 1e-3)
	_zooming = false
	grid_helper.pixels_per_beat = clampf(size.x * (1.0 - 2.0 * FRAME_MARGIN) / beats,
			zoom_min_pixels_per_beat, max_pixels_per_beat())
	set_scroll(float(r.x) / float(grid_helper.ppq) * grid_helper.pixels_per_beat - size.x * FRAME_MARGIN)


func _update_zoom_sensitivity() -> void:
	zoom_sensitivity_h = Utils.scroll_zoom_multiplier(str(Settings.get_value(Utils.SCROLL_ZOOM_SENSITIVITY_SETTING)))


func _on_setting_changed(key: String, _value) -> void:
	if key == Utils.SCROLL_ZOOM_SENSITIVITY_SETTING:
		_update_zoom_sensitivity()
	elif key.begins_with("appearance/waveform_"):
		# Two lanes for a stereo file whatever the arranger's channel setting (REQ-003).
		_force_split.call_deferred()


func _force_split() -> void:
	if waveform:
		waveform.channel_mode = WaveformView.ChannelMode.SPLIT


# ---------------------------------------------------------------------------
# Fades (REQ-009)
# ---------------------------------------------------------------------------

## True when the fade handles apply to `inst` (default: the bound instance): an audio instance
## that does not loop (a looped instance's timeline does not map to one stretch of the content
## axis; in track mode the same rule keeps the two views alike).
func fades_editable(inst: ClipInstance = null) -> bool:
	if inst == null:
		inst = instance
	return state != "none" and state != "empty" and inst != null and inst.clip != null \
			and inst.clip.type == Clip.ClipType.AUDIO and not inst.loop_enabled and grid_helper != null


## Axis tick where `inst` starts playing: its offset into the content in clip mode, its song tick
## in track mode.
func instance_axis_start(inst: ClipInstance) -> int:
	return inst.start_ticks if track_mode else inst.clip_offset


## The instances whose fades are drawn and can be dragged: the bound one in clip mode; in track
## mode every unlooped audio instance of the track that is at least partly on screen.
func fade_instances() -> Array[ClipInstance]:
	var out: Array[ClipInstance] = []
	if not track_mode:
		if fades_editable():
			out.append(instance)
		return out
	if track == null or grid_helper == null:
		return out
	var margin := FADE_HANDLE_SIZE / maxf(grid_helper.pixels_per_beat, 1e-6) * float(grid_helper.ppq)
	var lo := x_to_tick(0.0) - margin
	var hi := x_to_tick(size.x) + margin
	for inst in track.clip_instances:
		if float(inst.get_end_ticks()) >= lo and float(inst.start_ticks) <= hi and fades_editable(inst):
			out.append(inst)
	return out


## Fade-in end and fade-out start of `inst` (default: the bound instance) as axis ticks (fades
## shrunk in proportion when they overlap, as the engine plays them).
func fade_ticks(inst: ClipInstance = null) -> Vector2:
	if inst == null:
		inst = instance
	var duration := float(maxi(1, inst.duration_ticks))
	var fi := float(maxi(0, inst.fade_in_ticks))
	var fo := float(maxi(0, inst.fade_out_ticks))
	if fi + fo > duration:
		var k := duration / (fi + fo)
		fi *= k
		fo *= k
	var start := float(instance_axis_start(inst))
	return Vector2(start + fi, start + duration - fo)


## Handle rects of `inst` (default: the bound instance) keyed "in" / "out" in view coordinates;
## empty when its fades are not editable.
func fade_handle_rects(inst: ClipInstance = null) -> Dictionary:
	if inst == null:
		inst = instance
	if not fades_editable(inst):
		return {}
	var f := fade_ticks(inst)
	return AudioClipOverlay.handle_rects(tick_to_x(f.x), tick_to_x(f.y), FADE_HANDLE_SIZE)


## The fade handle under `pos`: {instance, kind}, empty for none.
func fade_hit(pos: Vector2) -> Dictionary:
	for inst in fade_instances():
		var rects := fade_handle_rects(inst)
		for kind in ["in", "out"]:
			if rects.has(kind) and (rects[kind] as Rect2).grow(FADE_HANDLE_GRAB).has_point(pos):
				return {"instance": inst, "kind": kind}
	return {}


func fade_handle_at(pos: Vector2) -> String:
	return str(fade_hit(pos).get("kind", ""))


func begin_fade_drag(kind: String, press_x: float, inst: ClipInstance = null) -> void:
	fade_instance = inst if inst != null else instance
	fade_drag = kind
	_fade_drag_start = fade_instance.get_fades()
	_fade_drag_press_x = press_x
	_show_fade_tooltip(kind, fade_instance)
	_redraw_overlay()


## Follow the pointer live, with the arranger's limits; fades don't snap to the grid.
func drag_fade_to(x: float) -> void:
	if fade_drag == "" or fade_instance == null:
		return
	var delta := roundi((x - _fade_drag_press_x) / grid_helper.pixels_per_beat * float(grid_helper.ppq))
	var fades := TimelineClip.dragged_fades(fade_drag, _fade_drag_start, delta, fade_instance.duration_ticks)
	fade_instance.set_fades(fades.x, fades.y)
	_show_fade_tooltip(fade_drag, fade_instance)
	_redraw_overlay()


## Record the drag as one undo step, like the arranger's handle.
func finish_fade_drag() -> void:
	if fade_drag == "" or fade_instance == null:
		fade_drag = ""
		return
	var kind := fade_drag
	var inst := fade_instance
	fade_drag = ""
	var new_fades := inst.get_fades()
	if new_fades != _fade_drag_start:
		HistoryUtil.record(PropertyCommand.new("Fade In" if kind == "in" else "Fade Out",
				inst, "set_fades", _fade_drag_start, new_fades).set_unpack_array())
	_fade_drag_start = []
	fade_instance = null
	if _fade_tooltip:
		_fade_tooltip.visible = false
	_redraw_overlay()


func _cancel_fade_drag() -> void:
	if fade_drag != "" and fade_instance != null and is_instance_valid(fade_instance) and not _fade_drag_start.is_empty():
		fade_instance.set_fades(int(_fade_drag_start[0]), int(_fade_drag_start[1]))
	fade_drag = ""
	fade_instance = null
	_fade_drag_start = []
	_fade_hover = ""
	_fade_hover_instance = null
	if _fade_tooltip:
		_fade_tooltip.visible = false


func _show_fade_tooltip(kind: String, inst: ClipInstance) -> void:
	var rects := fade_handle_rects(inst)
	if not rects.has(kind) or not is_inside_tree():
		return
	if _fade_tooltip == null:
		_fade_tooltip = ValueTooltip.attach(self)
	_fade_tooltip.set_text(FadeLabel.text(kind, FadeLabel.seconds_of(inst, kind, project)))
	_fade_tooltip.visible = true
	_fade_tooltip.place_above(get_global_transform() * (rects[kind] as Rect2))


func _set_fade_hover(hit: Dictionary) -> void:
	var kind: String = hit.get("kind", "")
	var inst: ClipInstance = hit.get("instance", null)
	if kind == _fade_hover and inst == _fade_hover_instance:
		return
	_fade_hover = kind
	_fade_hover_instance = inst
	mouse_default_cursor_shape = Control.CURSOR_HSIZE if kind != "" else Control.CURSOR_ARROW
	if kind == "":
		if _fade_tooltip and fade_drag == "":
			_fade_tooltip.visible = false
	else:
		_show_fade_tooltip(kind, inst)
	_redraw_overlay()


## The handle of `inst` (default: the bound instance) drawn highlighted: the dragged one, else the
## hovered one; "" when neither is on `inst`.
func active_fade_handle(inst: ClipInstance = null) -> String:
	if inst == null:
		inst = instance
	if fade_drag != "":
		return fade_drag if fade_instance == inst else ""
	return _fade_hover if _fade_hover_instance == inst else ""


# ---------------------------------------------------------------------------
# Track mode helpers
# ---------------------------------------------------------------------------

## The instance of `t` that plays at song tick `tick` ([start, end)), or null. Several overlap
## only by mistake; the last one in the list wins, as it is drawn on top in the arranger.
static func instance_at(t: Track, tick: int) -> ClipInstance:
	if t == null:
		return null
	var hit: ClipInstance = null
	for inst in t.clip_instances:
		if inst != null and tick >= inst.start_ticks and tick < inst.get_end_ticks():
			hit = inst
	return hit


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		_on_mouse_button(event)
	elif event is InputEventMouseMotion:
		_on_mouse_motion(event)
	elif event is InputEventKey and event.pressed:
		if Hotkeys.pressed(event, SPLIT_ACTION):
			split_requested.emit()
			accept_event()


func _on_mouse_button(event: InputEventMouseButton) -> void:
	if grid_helper == null:
		return
	match event.button_index:
		MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
			if not event.pressed:
				return
			var up := event.button_index == MOUSE_BUTTON_WHEEL_UP
			if event.shift_pressed:
				zoom_at(zoom_sensitivity_h if up else 1.0 / zoom_sensitivity_h, event.position.x)
			elif event.ctrl_pressed:
				return  # vertical zoom in the note editor; nothing to zoom here
			else:
				set_scroll(grid_helper.scroll_position + (-scroll_speed_h if up else scroll_speed_h))
			accept_event()
		MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT:
			if event.pressed:
				var left := event.button_index == MOUSE_BUTTON_WHEEL_LEFT
				set_scroll(grid_helper.scroll_position + (-scroll_speed_h if left else scroll_speed_h))
				accept_event()
		MOUSE_BUTTON_MIDDLE:
			_panning = event.pressed
			if event.pressed:
				grab_focus()
				_zooming = false
				_pan_start_mouse = event.position
				_pan_start_scroll = grid_helper.scroll_position
				_pan_start_ppb = grid_helper.pixels_per_beat
			accept_event()
		MOUSE_BUTTON_LEFT:
			if event.pressed:
				grab_focus()
				var hit := fade_hit(event.position)
				if not hit.is_empty():
					begin_fade_drag(hit.kind, event.position.x, hit.instance)
				elif instance != null or track_mode:
					seek_requested.emit(roundi(x_to_tick(event.position.x)))
			else:
				finish_fade_drag()
			accept_event()
		MOUSE_BUTTON_RIGHT:
			if event.pressed:
				grab_focus()
			elif (instance != null or track_mode) and fade_drag == "":
				context_menu_requested.emit(roundi(x_to_tick(event.position.x)), event.global_position)
			accept_event()


func _on_mouse_motion(event: InputEventMouseMotion) -> void:
	if _panning and grid_helper:
		var delta := event.position - _pan_start_mouse
		if event.shift_pressed:
			# Shift + middle drag: drag up to zoom in, anchored at the press point.
			var ppb := clampf(_pan_start_ppb * (1.0 - delta.y * pan_zoom_sensitivity / 50.0),
					zoom_min_pixels_per_beat, max_pixels_per_beat())
			var beat := (_pan_start_scroll + _pan_start_mouse.x) / _pan_start_ppb
			grid_helper.pixels_per_beat = ppb
			set_scroll(beat * ppb - _pan_start_mouse.x - delta.x)
		else:
			set_scroll(_pan_start_scroll - delta.x)
		accept_event()
	elif fade_drag != "":
		drag_fade_to(event.position.x)
		accept_event()
	else:
		_set_fade_hover(fade_hit(event.position))
