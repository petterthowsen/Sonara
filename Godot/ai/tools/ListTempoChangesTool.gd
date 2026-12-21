# ListTempoChangesTool.gd
# Reads the tempo map as tempo changes (TempoChangeToolUtil) and how it relates to the base tempo.
# The static helpers are shared with set_tempo_change, remove_tempo_change and the prompt context.
class_name ListTempoChangesTool extends AiTool


func get_name() -> String:
	return "list_tempo_changes"


func get_description() -> String:
	return "List tempo changes (tempo lane) in timeline order with bar.beat.tick, BPM and how the tempo gets there (jump from the tempo before, ramp from the previous change, or steady), plus the tempo before the first change and the base tempo they override."


func is_read_only() -> bool:
	return true


func execute(_args: Dictionary) -> Dictionary:
	var project = require_project()
	if project is Dictionary:
		return project
	var rows := rows_of(project)
	var data := {"base_bpm": project.tempo, "changes": rows}
	if rows.is_empty():
		return ok_text("No tempo changes; the base tempo %s BPM (set_tempo) plays throughout." % fmt_bpm(project.tempo), data)
	var lines: PackedStringArray = ["Base tempo %s BPM (set_tempo) is not used while tempo changes exist." % fmt_bpm(project.tempo)]
	var first: Dictionary = rows[0]
	if str(first.into) == "jump":
		lines.append("The song starts at %s BPM, which holds until %s." % [fmt_bpm(first.from_bpm), first.at])
	elif int(first.tick) > 0:
		lines.append("The first change's tempo also plays before it, back to 1.1.000.")
	lines.append("Tempo changes (each holds until the next one, unless that one ramps; the last holds to the end):")
	for r in rows:
		lines.append("- " + describe_row(r))
	return ok_text("\n".join(lines), data)


## One row per tempo change (hold points are not changes); see TempoChangeToolUtil.rows_of.
static func rows_of(project: Project) -> Array:
	return TempoChangeToolUtil.rows_of(project)


## `17.1.000 90 BPM, jump from 120` / `25.1.000 140 BPM, ramp from 90 at 17.1.000`.
static func describe_row(row: Dictionary) -> String:
	return TempoChangeToolUtil.describe_row(row)


## Semicolon-joined rows for the prompt and tool results, capped at `cap` entries.
static func summary(project: Project, cap: int = 24) -> String:
	return TempoChangeToolUtil.summary(project, cap)


## `bar.beat.tick` of a song tick, bars counted through the time signature map (as the ruler).
static func where(project: Project, tick: int) -> String:
	return TempoChangeToolUtil.where(project, tick)


## `120` or `92.5`.
static func fmt_bpm(bpm: float) -> String:
	return TempoChangeToolUtil.fmt_bpm(bpm)
