# SliceMarkerOverlay.gd
# Draws the slice dialog's preview markers over its waveform (spec 060): a line at every cut and
# the parts Strip silence removes dimmed. Positions are local pixels, set by SliceDialog.
class_name SliceMarkerOverlay extends Control

@export var cut_color := Color(1.0, 0.8, 0.25, 0.95)
@export var dim_color := Color(0.0, 0.0, 0.0, 0.6)

## Local x of each cut line.
var cuts := PackedFloat32Array():
	set(v):
		cuts = v
		queue_redraw()
## Removed ranges: x = left, y = right, in local pixels.
var dimmed: Array[Vector2] = []:
	set(v):
		dimmed = v
		queue_redraw()


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func set_markers(p_cuts: PackedFloat32Array, p_dimmed: Array[Vector2]) -> void:
	cuts = p_cuts
	dimmed = p_dimmed


func _draw() -> void:
	for r in dimmed:
		if r.y > r.x:
			draw_rect(Rect2(r.x, 0.0, r.y - r.x, size.y), dim_color)
	for x in cuts:
		draw_rect(Rect2(roundf(x), 0.0, 1.0, size.y), cut_color)
