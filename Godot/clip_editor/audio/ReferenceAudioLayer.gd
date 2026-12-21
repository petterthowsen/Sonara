## ReferenceAudioLayer.gd
## Reference audio behind the notes (spec 062 REQ-013–015): one dimmed, mono-summed WaveformView
## per audio clip instance of the chosen track, at the song positions where they play, on the
## note editor's axis. MidiEditor puts it in its HScroll behind the notes (content coordinates),
## so horizontal scrolling moves it for free; it lays its views out only on zoom
## (`GridHelper.scale_changed`) and model changes, never on scroll. MidiEditor keeps the one band
## that holds the views on the visible height of the note area (`set_band`). Never takes the mouse.
##
## The audio view's track mode (spec 062 REQ-016) uses the same layer for the focus track, set up
## with `use_in_audio_view()`: full opacity, stereo lanes, every loop pass, and `viewport_space`.
## There the layer does not scroll; the few views near the screen are clipped to the visible
## range on every scroll (the audio view zooms down to samples, where a view's position and width
## in content pixels no longer fit a float). Laying out still happens only on zoom and model
## changes.
class_name ReferenceAudioLayer extends Control

## Every layout ends with this (the audio view redraws its overlay).
signal laid_out

## Opacity of the whole layer: dimmed so the notes and grid stay readable.
const DIM_ALPHA := 0.32

var grid_helper: GridHelper = null:
	set(gh):
		if grid_helper == gh:
			return
		if grid_helper and grid_helper.scale_changed.is_connected(queue_rebuild):
			grid_helper.scale_changed.disconnect(queue_rebuild)
			grid_helper.changed.disconnect(_on_grid_changed)
		grid_helper = gh
		if grid_helper:
			grid_helper.scale_changed.connect(queue_rebuild)
			grid_helper.changed.connect(_on_grid_changed)
		queue_rebuild()

## The reference track (null = none) and its project.
var track: Track = null
var project: Project = null
## Track mode: song ticks. Clip mode: clip-content ticks of `bound` (the instance the note editor
## is bound to), so a shared clip aligns to the bound instance (REQ-012).
var track_mode := false
var bound: ClipInstance = null

## The placement of the last layout: see `layout()`.
var entries: Array[Dictionary] = []
## How many layouts ran; the performance test checks that scrolling adds none.
var rebuilds := 0
## How many times the views near the visible range were re-picked (a coarse scroll step).
var culls := 0

## Draw every pass of a looped instance, as the arranger does (else the first pass only).
var loop_repeats := false
## How the views draw a stereo file.
var channel_mode: int = WaveformView.ChannelMode.MONO_SUM
## The layer sits still over the visible area (its parent's rect) instead of scrolling inside a
## ScrollContainer: the views near the screen are placed in view coordinates on every scroll.
var viewport_space := false

var _band := Control.new()
var _views: Array[WaveformView] = []
## Indices of the entries near the visible range, from the last cull.
var _near: Array[int] = []
var _watched: Array = []  # [Signal, Callable]
var _rebuild_queued := false
## Scroll step (half a view width) the culling was last done for; -1 forces a pass.
var _cull_step := -1


func _init() -> void:
	if name == &"":
		name = "ReferenceAudio"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	modulate.a = DIM_ALPHA
	_band.name = "Band"
	_band.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_band)
	resized.connect(_force_cull)


## Set up for the audio view's track mode: full opacity, stereo lanes, every loop pass, still over
## the view (see the class comment).
func use_in_audio_view() -> void:
	modulate.a = 1.0
	channel_mode = WaveformView.ChannelMode.SPLIT
	loop_repeats = true
	viewport_space = true
	for view in _views:
		view.channel_mode = channel_mode


## Show `t`'s audio clips (null clears the layer).
func set_reference(t: Track, p: Project) -> void:
	track = t
	project = p
	_rewatch()
	queue_rebuild()


## The note editor's axis: song ticks in track mode, else the content ticks of `bound_instance`.
func set_axis(is_track_mode: bool, bound_instance: ClipInstance) -> void:
	if track_mode == is_track_mode and bound == bound_instance:
		return
	track_mode = is_track_mode
	bound = bound_instance
	_rewatch()
	queue_rebuild()


## The visible part of the note area, in this layer's coordinates (MidiEditor's vertical scroll
## and height). One control moves; the views follow through their anchors.
func set_band(y: float, height: float) -> void:
	_band.position = Vector2(0.0, y)
	_band.size = Vector2(maxf(size.x, 1.0), maxf(height, 0.0))
	_force_cull()  # the view may have been resized


## Song tick at axis tick 0: 0 in track mode, where the bound instance's content starts in clip mode.
func origin_tick() -> int:
	if track_mode or bound == null:
		return 0
	return bound.content_origin_ticks()


## Where each audio instance of `instances` draws on an axis whose tick 0 is song tick
## `origin_tick`: `{instance, x, width, start_frame, frames_per_pixel, frames_per_tick, reverse,
## gain}` in pixels at `pixels_per_beat`. A looped instance draws its first pass only, or with
## `repeats` one entry per pass (`ClipInstance.get_loop_segments`, as the arranger draws them).
## Instances without ready peak data are left out (the layer lays out again when it arrives).
static func layout(instances: Array, p: Project, pixels_per_beat: float, ppq: int, origin: int,
		repeats := false) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var q := float(maxi(1, ppq))
	for inst: ClipInstance in instances:
		if inst == null or inst.clip == null or inst.clip.type != Clip.ClipType.AUDIO:
			continue
		var params := AudioClipTiming.waveform_params(inst, p, pixels_per_beat)
		if params.is_empty():
			continue
		var segments: Array[Vector3i] = [Vector3i(0, inst.duration_ticks, inst.clip_offset)]
		if inst.loop_enabled and inst.loop_length_ticks > 0:
			segments = inst.get_loop_segments() if repeats else inst.get_loop_segments(1)
		var fpt := float(params.frames_per_tick)
		for seg in segments:
			out.append({
				"instance": inst,
				"x": float(inst.start_ticks + seg.x - origin) / q * pixels_per_beat,
				"width": float(seg.y - seg.x) / q * pixels_per_beat,
				"start_frame": float(seg.z) * fpt,
				"frames_per_pixel": float(params.frames_per_pixel),
				"frames_per_tick": fpt,
				"reverse": inst.reverse_enabled,
				"gain": inst.gain_linear(),
			})
	return out


## Lay out again once this frame (several changes in one frame cost one layout).
func queue_rebuild(_a = null) -> void:
	if _rebuild_queued:
		return
	_rebuild_queued = true
	rebuild_now.call_deferred()


func rebuild_now() -> void:
	_rebuild_queued = false
	rebuilds += 1
	entries.clear()
	if track != null and grid_helper != null:
		entries = layout(track.clip_instances, project, grid_helper.pixels_per_beat, grid_helper.ppq,
				origin_tick(), loop_repeats)
	while _views.size() < entries.size():
		var view := WaveformView.new()
		view.follow_settings = false
		view.channel_mode = channel_mode
		view.placeholder_text = ""
		view.anchor_top = 0.0
		view.anchor_bottom = 1.0
		_band.add_child(view)
		_views.append(view)
	var paint := Utils.display_color(track.color) if track else Color.WHITE
	for i in _views.size():
		var view := _views[i]
		if i >= entries.size():
			view.visible = false
			view.data = null
			continue
		var e: Dictionary = entries[i]
		var inst: ClipInstance = e.instance
		view.visible = true
		view.color = paint
		view.data = inst.clip.audio_source.data
		view.reverse = e.reverse
		view.gain = e.gain
		view.offset_left = e.x
		view.offset_right = e.x + e.width
		view.offset_top = 0.0
		view.offset_bottom = 0.0
		view.frames_per_pixel = e.frames_per_pixel
		view.start_frame = e.start_frame
	_force_cull()
	laid_out.emit()


## Only the views within a view width either side of the screen are shown and processed (each
## WaveformView follows its visible slice every frame). Re-picked when the scroll crosses a step
## of half a view width, so a scroll frame does no per-clip work.
func _on_grid_changed() -> void:
	if grid_helper == null:
		return
	if _scroll_step() != _cull_step:
		_cull()
	elif viewport_space:
		_place_near()


func _force_cull() -> void:
	_cull_step = -1
	if grid_helper:
		_cull()


## Width of the visible note area: the HScroll this layer sits in (its own width otherwise).
func _view_width() -> float:
	var parent := get_parent() as Control
	return maxf(parent.size.x if parent else size.x, 128.0)


func _scroll_step() -> int:
	return floori(grid_helper.scroll_position / (_view_width() * 0.5))


func _cull() -> void:
	_cull_step = _scroll_step()
	culls += 1
	var width := _view_width()
	var lo := grid_helper.scroll_position - width
	var hi := grid_helper.scroll_position + 2.0 * width
	_near.clear()
	for i in mini(entries.size(), _views.size()):
		var e: Dictionary = entries[i]
		var near: bool = e.x + e.width >= lo and e.x <= hi
		if near:
			_near.append(i)
		_views[i].visible = near
		_views[i].process_mode = Node.PROCESS_MODE_INHERIT if near else Node.PROCESS_MODE_DISABLED
	if viewport_space:
		_place_near()


## Viewport space: put each view near the screen over the visible part of its entry, in view
## coordinates, starting at the frame shown there (the audio view's clip-mode placement). Only the
## views near the screen are touched.
func _place_near() -> void:
	var w := size.x
	var scroll := grid_helper.scroll_position
	for i in _near:
		if i >= entries.size() or i >= _views.size():
			continue
		var e: Dictionary = entries[i]
		var view := _views[i]
		var left: float = e.x - scroll
		var x0 := clampf(left, -2.0, w + 2.0)
		var x1 := clampf(left + e.width, x0, w + 2.0)
		view.visible = x1 > x0
		view.offset_left = x0
		view.offset_right = x1
		view.start_frame = e.start_frame + (x0 - left) * e.frames_per_pixel


## Watch the reference track's instances and clips, and the bound instance (its position moves the
## clip-mode axis). Rebuilds on any of them; the list is redone when instances come and go.
func _rewatch() -> void:
	for pair in _watched:
		if (pair[0] as Signal).is_connected(pair[1]):
			(pair[0] as Signal).disconnect(pair[1])
	_watched.clear()
	if track != null:
		_watch(track.clip_instance_added, _on_instances_changed)
		_watch(track.clip_instance_removed, _on_instances_changed)
		var clips := {}
		for inst in track.clip_instances:
			_watch(inst.instance_modified, queue_rebuild)
			_watch(inst.clip_changed, _on_instances_changed)
			if inst.clip and not clips.has(inst.clip):
				clips[inst.clip] = true
				_watch(inst.clip.clip_modified, queue_rebuild)
				_watch(inst.clip.waveform_ready, queue_rebuild)
	if bound != null and not track_mode:
		_watch(bound.instance_modified, queue_rebuild)
	if project != null and project.tempo_map != null:
		_watch(project.tempo_map.changed, queue_rebuild)  # Raw clips map through the tempo


func _watch(sig: Signal, cb: Callable) -> void:
	if sig.is_connected(cb):
		return
	sig.connect(cb)
	_watched.append([sig, cb])


func _on_instances_changed(_x = null) -> void:
	_rewatch()
	queue_rebuild()
