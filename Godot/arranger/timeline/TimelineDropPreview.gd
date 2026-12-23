# TimelineDropPreview.gd
# Ghost of a file drop on the arranger timeline: the clips where they would land and, for new
# tracks, their rows with the track name. Drawn from a TimelineDropTarget on a click-through
# overlay (like DropIndicator), so showing it never shifts layout.
class_name TimelineDropPreview extends Control

const COLOR := DropIndicator.DEFAULT_COLOR
const FONT_SIZE := 12
const TEXT_MARGIN := 8.0

var _target: TimelineDropTarget = null
## Global rect of the track header column, where new tracks show their names.
var _headers := Rect2()


func _init() -> void:
	top_level = true
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	clip_contents = true
	z_index = 100
	visible = false


## Draw `target` inside the global rect `area` (timeline and header column); `headers` is the
## header column's part of it.
func show_target(target: TimelineDropTarget, area: Rect2, headers: Rect2) -> void:
	_target = target
	_headers = headers
	global_position = area.position
	size = area.size
	visible = true
	queue_redraw()


func clear() -> void:
	_target = null
	visible = false


func _draw() -> void:
	if _target == null:
		return
	for lane in _target.preview_lanes:
		var row: Rect2 = lane.row
		if row.has_area():
			draw_rect(_local(row), Color(COLOR, 0.1))
			if _headers.has_area():
				var header := Rect2(_headers.position.x, row.position.y, _headers.size.x, row.size.y)
				draw_rect(_local(header), Color(COLOR, 0.25))
				_draw_name(header, lane.name)
		for clip in lane.clips:
			var rect: Rect2 = clip.rect
			# The part right of the header column, which covers the scrolled-out timeline.
			var left := maxf(rect.position.x, _headers.end.x)
			rect = Rect2(left, rect.position.y, rect.end.x - left, rect.size.y).grow(-1.0)
			if rect.size.x <= 0.0:
				continue
			draw_rect(_local(rect), Color(COLOR, 0.35))
			draw_rect(_local(rect), COLOR, false, 1.0)
			_draw_name(rect, clip.name)


func _draw_name(rect: Rect2, text: String) -> void:
	var width := rect.size.x - TEXT_MARGIN * 2.0
	if width <= 0.0:
		return
	var at := _local(rect).position + Vector2(TEXT_MARGIN, FONT_SIZE + 4.0)
	draw_string(get_theme_default_font(), at, text, HORIZONTAL_ALIGNMENT_LEFT, width, FONT_SIZE, Color.WHITE)


func _local(rect: Rect2) -> Rect2:
	return Rect2(rect.position - global_position, rect.size)
