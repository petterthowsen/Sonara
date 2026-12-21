## AudioClipOverlay.gd
## The audio view's single `_draw` (spec 062), above the waveform: grid lines, the dimmed ranges
## outside the played part (clip mode), the instance edges and load states (track mode), the fade
## curves and handles, and the playhead. Reads everything from its AudioClipView (`view`) and
## draws in view coordinates; never takes the mouse.
class_name AudioClipOverlay extends Control

@export var bar_line_color := Color(0.6431373, 0.6431373, 0.6431373, 0.39215687)
@export var beat_line_color := Color(0.6117647, 0.6117647, 0.6117647, 0.29411766)
@export var subdivision_line_color := Color(0.63529414, 0.63529414, 0.63529414, 0.1764706)
@export var dim_color := Color(0, 0, 0, 0.45)
@export var playhead_color := Color(1, 1, 1, 0.9)
@export var edge_color := Color(1, 1, 1, 0.22)
@export var state_text_color := Color(0.7, 0.7, 0.7, 0.9)

## The AudioClipView this overlay draws for (set by the view).
var view: Control = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## Fade handle rects keyed "in" / "out": squares of `handle_size` centred on the fade-in end and
## the fade-out start, just below the top edge.
static func handle_rects(fade_in_x: float, fade_out_x: float, handle_size: float) -> Dictionary:
	var half := handle_size * 0.5
	var box := Vector2.ONE * handle_size
	return {
		"in": Rect2(Vector2(fade_in_x - half, 2.0), box),
		"out": Rect2(Vector2(fade_out_x - half, 2.0), box),
	}


func _draw() -> void:
	if view == null or view.grid_helper == null or size.x <= 0.0:
		return
	_draw_grid()
	_draw_dim_ranges()
	_draw_track_instances()
	_draw_fades()
	_draw_playhead()


func _draw_grid() -> void:
	for line in view.grid_helper.get_visible_grid_lines(0.0, size.x):
		var x: float = line.x
		if x < 0.0 or x > size.x:
			continue
		var w: float = line.width()
		draw_rect(Rect2(roundf(x) - floorf(w * 0.5), 0.0, w, size.y),
				line.color(subdivision_line_color, beat_line_color, bar_line_color), true, -1.0, false)


func _draw_dim_ranges() -> void:
	if view.state != "ready":
		return
	for r: Vector2i in view.dim_ranges:
		var x0 := clampf(view.tick_to_x(float(r.x)), 0.0, size.x)
		var x1 := clampf(view.tick_to_x(float(r.y)), 0.0, size.x)
		if x1 > x0:
			draw_rect(Rect2(x0, 0.0, x1 - x0, size.y), dim_color)


## Track mode: a thin line at each edge of the instances on screen (gaps are left empty), and the
## loading or missing-file state of an instance whose waveform is not drawn.
func _draw_track_instances() -> void:
	if not view.track_mode or view.track == null:
		return
	var lo: float = view.x_to_tick(0.0)
	var hi: float = view.x_to_tick(size.x)
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	for inst: ClipInstance in view.track.clip_instances:
		if inst == null or float(inst.get_end_ticks()) < lo or float(inst.start_ticks) > hi:
			continue
		var x0: float = view.tick_to_x(float(inst.start_ticks))
		var x1: float = view.tick_to_x(float(inst.get_end_ticks()))
		for x in [x0, x1]:
			if x >= -1.0 and x <= size.x + 1.0:
				draw_rect(Rect2(roundf(x), 0.0, 1.0, size.y), edge_color)
		var text := track_instance_state_text(inst)
		if text != "" and font != null:
			var tx := clampf(x0, 0.0, size.x) + 6.0
			if tx < x1 - 6.0:
				draw_string(font, Vector2(tx, size.y * 0.5), text, HORIZONTAL_ALIGNMENT_LEFT,
						maxf(0.0, x1 - 6.0 - tx), font_size, state_text_color)


## What a track-mode instance says in place of its waveform: missing file, still loading, or ""
## once its waveform is drawn.
static func track_instance_state_text(inst: ClipInstance) -> String:
	var clip := inst.clip
	if clip == null or clip.type != Clip.ClipType.AUDIO:
		return ""
	if clip.load_state == Clip.LoadState.FAILED:
		return "Audio file missing"
	var data: WaveformData = clip.audio_source.data if clip.audio_source else null
	if data == null or not data.is_ready():
		return "Loading waveform…"
	return ""


func _draw_fades() -> void:
	var accent := Color("#624d99")
	var theme := ThemeDB.get_project_theme()
	if theme != null and theme.has_color(&"accent_primary", &"Sonara"):
		accent = UiColors.role(&"accent_primary")
	for inst: ClipInstance in view.fade_instances():
		_draw_instance_fades(inst, accent)


func _draw_instance_fades(inst: ClipInstance, accent: Color) -> void:
	var axis_start: float = float(view.instance_axis_start(inst))
	var start_x: float = view.tick_to_x(axis_start)
	var end_x: float = view.tick_to_x(axis_start + float(inst.duration_ticks))
	var f: Vector2 = view.fade_ticks(inst)
	var in_x: float = view.tick_to_x(f.x)
	var out_x: float = view.tick_to_x(f.y)
	var top := 0.0
	var bottom := size.y - 1.0
	if in_x - start_x >= 0.5:
		_draw_fade_curve(start_x, in_x, true, top, bottom)
	if end_x - out_x >= 0.5:
		_draw_fade_curve(out_x, end_x, false, top, bottom)
	var active: String = view.active_fade_handle(inst)
	var rects: Dictionary = view.fade_handle_rects(inst)
	for kind in rects:
		var rect: Rect2 = rects[kind]
		if rect.end.x < 0.0 or rect.position.x > size.x:
			continue
		draw_rect(rect, Color.WHITE if kind == active else accent.lightened(0.35))
		draw_rect(rect, Color(0, 0, 0, 0.6), false, 1.0)


## One fade with the area above the curve dimmed, sampled only over its visible part.
func _draw_fade_curve(x0: float, x1: float, rising: bool, top: float, bottom: float) -> void:
	var w := x1 - x0
	var t0 := clampf((-2.0 - x0) / w, 0.0, 1.0)
	var t1 := clampf((size.x + 2.0 - x0) / w, 0.0, 1.0)
	if t1 <= t0:
		return
	var curve := FadeLabel.curve_points(x0, x1, rising, top, bottom, t0, t1)
	# Close the area above the curve, skipping a corner the curve already reaches (a repeated
	# point breaks the triangulation).
	var shade := curve.duplicate()
	if curve[-1].y > top + 0.01:
		shade.append(Vector2(curve[-1].x, top))
	if curve[0].y > top + 0.01:
		shade.append(Vector2(curve[0].x, top))
	if shade.size() >= 3:
		draw_colored_polygon(shade, Color(0, 0, 0, 0.35))
	draw_polyline(curve, Color(1, 1, 1, 0.75), 1.0, true)


func _draw_playhead() -> void:
	if view.playhead_ticks < 0:
		return
	var x: float = view.tick_to_x(float(view.playhead_ticks))
	if x < -2.0 or x > size.x + 2.0:
		return
	draw_rect(Rect2(roundf(x) - 1.0, 0.0, 2.0, size.y), playhead_color)
