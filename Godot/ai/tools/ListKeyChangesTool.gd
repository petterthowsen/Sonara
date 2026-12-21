# ListKeyChangesTool.gd
# Reads the base key (project scale) and the key change map. The static helpers (root and scale
# parsing, key names) are shared with set_key_change, remove_key_change and the prompt context.
class_name ListKeyChangesTool extends AiTool


## Common names that the catalogue spells differently (same intervals).
const SCALE_ALIASES := {
	"minor": "natural_minor",
	"aeolian": "natural_minor",
	"ionian": "major",
}


func get_name() -> String:
	return "list_key_changes"


func get_description() -> String:
	return "List the base key (from bar 1) and the key changes after it in timeline order, with bar.beat.tick, root and scale."


func is_read_only() -> bool:
	return true


func execute(_args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var base := project.get_scale() as MusicalScale
	var rows := rows_of(project)
	var data := {"base": compact_key(base), "changes": rows}
	if rows.is_empty():
		return ok_text("No key changes; the base key %s applies throughout." % key_name(base), data)
	var lines: PackedStringArray = ["Base key (from 1.1.000): %s." % key_name(base), "Key changes (each holds until the next):"]
	for r in rows:
		lines.append("- %s %s" % [r.at, r.key])
	return ok_text("\n".join(lines), data)


## One row per key change: {at, root, scale, key}.
static func rows_of(project: Project) -> Array:
	var rows: Array = []
	for c in project.key_change_map.changes:
		var row := compact_key(MusicalScale.make(int(c.root), str(c.type_id)))
		row["at"] = ListTempoChangesTool.where(project, int(c.tick))
		rows.append(row)
	return rows


## {root, scale, key}: root in the key's spelling, scale as its catalogue id, key as display text.
static func compact_key(s: MusicalScale) -> Dictionary:
	return {"root": s.root_name(), "scale": s.type_id, "key": key_name(s)}


## `D Dorian (dorian)`, or `no scale (none)`: the display name plus the id to pass back.
static func key_name(s: MusicalScale) -> String:
	if s.is_none():
		return "no scale (none)"
	return "%s (%s)" % [s.display_name(), s.type_id]


## True when `a` and `b` sound the same: same scale, and same root unless there is no scale.
static func same_key(a: MusicalScale, b: MusicalScale) -> bool:
	return a.type_id == b.type_id and (a.is_none() or a.root == b.root)


## Base key and key changes on one line, for the prompt.
static func summary(project: Project, cap: int = 24) -> String:
	var text := "%s from 1.1.000" % key_name(project.get_scale())
	var rows := rows_of(project)
	var bits: PackedStringArray = []
	for r in rows:
		if bits.size() >= cap:
			bits.append("+%d more" % (rows.size() - cap))
			break
		bits.append("%s at %s" % [r.key, r.at])
	if bits.is_empty():
		return text + ", no key changes"
	return text + "; changes: " + ", ".join(bits)


## Pitch class 0–11 from a note name (`F#`, `Bb`, `e♭`), or -1.
static func parse_root(text: String) -> int:
	var s := text.strip_edges().replace("♯", "#").replace("♭", "b")
	if s.is_empty():
		return -1
	var letter := s.substr(0, 1).to_upper()
	var base := ["C", "", "D", "", "E", "F", "", "G", "", "A", "", "B"].find(letter)
	if letter.is_empty() or base < 0:
		return -1
	var pc := base
	for ch in s.substr(1):
		if ch == "#":
			pc += 1
		elif ch == "b" or ch == "B":
			pc -= 1
		else:
			return -1
	return posmod(pc, 12)


## Catalogue id from an id or a label in any case (`natural_minor`, `Natural Minor`,
## `Phrygian Dominant`), plus a few common aliases (`minor`). "" when unknown.
static func parse_scale(text: String) -> String:
	var key := _scale_key(text)
	if key.is_empty():
		return ""
	if SCALE_ALIASES.has(key):
		return SCALE_ALIASES[key]
	for t in MusicalScale.TYPES:
		if _scale_key(t.id) == key or _scale_key(t.label) == key:
			return t.id
	return ""


static func _scale_key(text: String) -> String:
	return text.strip_edges().to_lower().replace("-", " ").replace("_", " ").replace("(", "").replace(")", "").replace("  ", " ")


## `Unknown scale 'x'. Scales: none, major, …`
static func unknown_scale(text: String) -> Dictionary:
	var ids: PackedStringArray = []
	for t in MusicalScale.TYPES:
		ids.append(t.id)
	return fail("Unknown scale '%s'. Use one of: %s" % [text, ", ".join(ids)])
