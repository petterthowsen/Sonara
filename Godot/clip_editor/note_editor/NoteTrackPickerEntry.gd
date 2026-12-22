## One track in the NoteTrackPicker's list: its name on a rounded box in the track's colour,
## with the track list's white border when it is the selected track.
class_name NoteTrackPickerEntry extends Button

const HOVER_LIGHTEN := 0.2
## Colours darker than this (luminance of the sRGB values) get white text, lighter ones black.
const WHITE_TEXT_BELOW := 0.55


func show_track(track: Track, selected: bool) -> void:
	text = track.name
	var bg := Utils.display_color(track.color)
	_set_box(&"normal", bg, selected)
	_set_box(&"hover", bg.lightened(HOVER_LIGHTEN), selected)
	_set_box(&"pressed", bg.darkened(HOVER_LIGHTEN), selected)
	var font_color := Color.WHITE if bg.get_luminance() < WHITE_TEXT_BELOW else Color.BLACK
	for item in [&"font_color", &"font_hover_color", &"font_pressed_color", &"font_hover_pressed_color"]:
		add_theme_color_override(item, font_color)


func _set_box(state: StringName, color: Color, selected: bool) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(6)
	box.content_margin_left = 10
	box.content_margin_right = 10
	box.content_margin_top = 4
	box.content_margin_bottom = 4
	if selected:
		box.set_border_width_all(1)
		box.border_color = UiColors.role(&"border_selected")
	add_theme_stylebox_override(state, box)
