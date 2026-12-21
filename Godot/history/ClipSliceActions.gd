# ClipSliceActions.gd
# Slice… plan (spec 060): maps an audio clip instance to the blocks of its peak file it plays,
# turns detection results (AudioSlicer, in blocks) into song-tick ranges, builds the pieces with
# their fades and returns the commands that replace the instance by them.
class_name ClipSliceActions extends RefCounted


## True when `inst` can be sliced: an unlooped audio instance whose waveform data is loaded.
static func can_slice(inst: ClipInstance) -> bool:
	if inst == null or inst.loop_enabled or inst.clip == null or inst.clip.type != Clip.ClipType.AUDIO:
		return false
	var source := inst.clip.audio_source
	return source != null and source.data != null and source.data.is_ready()


## The level-0 blocks of the peak file that `inst` plays, as it plays them (REQ-006): honours the
## offset, length, reverse and stretch mode. Returns `{path, first_block, block_count, reversed,
## frames_per_tick, base_block, block_seconds, display_origin}`, where `display_origin` is the
## content frame (in play order) at the left edge of block 0 of the analysed arrays; the arrays are
## to be reversed for a reversed instance. Empty when the instance can't be sliced.
static func played_blocks(inst: ClipInstance, project: Project) -> Dictionary:
	if not can_slice(inst):
		return {}
	var data := inst.clip.audio_source.data
	var tempo_map: TempoMap = project.tempo_map if project else null
	var tempo: float = project.tempo if project else 120.0
	var ppq: int = project.ppq if project else 960
	var fpt := AudioClipTiming.frames_per_tick(inst.clip, inst.start_ticks, tempo_map, tempo, ppq,
			float(data.source_sample_rate))
	var bb := maxi(1, data.base_block)
	var frames := float(data.frames)
	var d0 := float(inst.clip_offset) * fpt
	var d1 := float(inst.clip_offset + inst.duration_ticks) * fpt
	var s0 := d0
	var s1 := d1
	if inst.reverse_enabled:
		s0 = frames - d1
		s1 = frames - d0
	s0 = clampf(s0, 0.0, frames)
	s1 = clampf(s1, 0.0, frames)
	var first := floori(s0 / bb)
	var last := ceili(s1 / bb)
	var count := maxi(0, last - first)
	var origin := float(first * bb)
	if inst.reverse_enabled:
		origin = frames - float((first + count) * bb)
	return {
		"path": data.path,
		"first_block": first,
		"block_count": count,
		"reversed": inst.reverse_enabled,
		"frames_per_tick": fpt,
		"base_block": bb,
		"block_seconds": float(bb) / float(maxi(1, data.source_sample_rate)),
		"display_origin": origin,
	}


## Read the envelope `played_blocks` describes, in play order (reversed for a reversed instance).
## Returns WaveformEnvelope.read's result. Thread-safe.
static func read_envelope(info: Dictionary) -> Dictionary:
	var env := WaveformEnvelope.read(str(info.path), int(info.first_block), int(info.block_count))
	if env.has("error") or not bool(info.reversed):
		return env
	var peak: PackedFloat32Array = env.peak
	var rms: PackedFloat32Array = env.rms
	peak.reverse()
	rms.reverse()
	env.peak = peak
	env.rms = rms
	return env


## Song tick at the left edge of analysed block `block` of `inst` (not clamped).
static func block_to_tick(inst: ClipInstance, info: Dictionary, block: int) -> int:
	var frame := float(info.display_origin) + float(block) * float(info.base_block)
	return inst.start_ticks + roundi(frame / float(info.frames_per_tick)) - inst.clip_offset


## Block ranges of the analysed arrays as song-tick ranges of `inst`, clamped to the instance.
## Ranges shorter than one tick are dropped.
static func ranges_to_ticks(inst: ClipInstance, info: Dictionary, ranges: Array[Vector2i]) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var lo := inst.start_ticks
	var hi := inst.get_end_ticks()
	for r in ranges:
		var a := clampi(block_to_tick(inst, info, r.x), lo, hi)
		var b := clampi(block_to_tick(inst, info, r.y), lo, hi)
		if r.x <= 0:
			a = lo
		if r.y >= int(info.block_count):
			b = hi
		if not out.is_empty():
			a = maxi(a, out[-1].y)
		if b - a >= 1:
			out.append(Vector2i(a, b))
	return out


## Transient cuts (block positions) as contiguous block ranges covering all `block_count` blocks.
static func cuts_to_ranges(cuts: PackedInt32Array, block_count: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var start := 0
	for c in cuts:
		if c <= start or c >= block_count:
			continue
		out.append(Vector2i(start, c))
		start = c
	if block_count > start:
		out.append(Vector2i(start, block_count))
	return out


## True when `ranges` (song ticks) leave `inst` as it is: one range covering the whole instance.
## No range at all (everything silent) also counts as unchanged: the instance is left alone.
static func is_unchanged(inst: ClipInstance, ranges: Array[Vector2i]) -> bool:
	return ranges.is_empty() or (ranges.size() == 1 and ranges[0].x <= inst.start_ticks
			and ranges[0].y >= inst.get_end_ticks())


## Unplaced pieces of `inst` for `ranges` (song ticks, ascending) (REQ-008 - REQ-010). Each piece
## keeps the gain, reverse and mute of `inst` and plays the same source at the same tick, unless
## `close_gaps` packs them back to back from the instance start. Edges made by a cut get a fade
## of `edge_fade_ticks` (at most half the piece): fade-out always, fade-in only with
## `fade_in_on_cuts` (Strip silence). The instance's own fade-in stays on the first piece and its
## fade-out on the last piece when they are set.
static func pieces(inst: ClipInstance, ranges: Array[Vector2i], edge_fade_ticks: int,
		fade_in_on_cuts: bool, close_gaps: bool) -> Array[ClipInstance]:
	var out: Array[ClipInstance] = []
	var start := inst.start_ticks
	var end := inst.get_end_ticks()
	var valid: Array[Vector2i] = []
	for r in ranges:
		var a := maxi(r.x, start)
		var b := mini(r.y, end)
		if b - a >= 1:
			valid.append(Vector2i(a, b))
	var cursor := start
	for i in valid.size():
		var r := valid[i]
		var p := ClipRangeActions.piece(inst, r.x, r.y)
		var length := r.y - r.x
		var edge := clampi(edge_fade_ticks, 0, length / 2)
		var fade_in := 0
		var fade_out := 0
		var first := i == 0
		var last := i == valid.size() - 1
		if first and inst.fade_in_ticks > 0:
			fade_in = mini(inst.fade_in_ticks, length)
		elif r.x > start and fade_in_on_cuts:
			fade_in = edge
		if last and inst.fade_out_ticks > 0:
			fade_out = inst.fade_out_ticks
		elif r.y < end:
			fade_out = edge
		fade_out = clampi(fade_out, 0, length - fade_in)
		p.fade_in_ticks = fade_in
		p.fade_out_ticks = fade_out
		if close_gaps:
			p.start_ticks = cursor
			cursor += length
		out.append(p)
	return out


## Replace `inst` by `new_pieces` on its track: delete it, create every piece. Applies the
## commands as it builds them and returns them; the caller records them as one step.
static func apply(inst: ClipInstance, new_pieces: Array[ClipInstance]) -> Array[Command]:
	var cmds: Array[Command] = []
	var track := inst.track
	if track == null or new_pieces.is_empty():
		return cmds
	_apply(cmds, ClipInstanceDeleteCommand.new(track, inst))
	for p in new_pieces:
		_apply(cmds, ClipInstanceCreateCommand.new(track, inst.clip, p.start_ticks, p.duration_ticks, null, false, p))
	return cmds


static func _apply(cmds: Array[Command], cmd: Command) -> void:
	cmd.do()
	cmds.append(cmd)
