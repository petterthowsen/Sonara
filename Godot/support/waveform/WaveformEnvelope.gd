## WaveformEnvelope.gd
## CPU-side level envelope of an engine peak file (spec 060): level 0, plane A, for a range of
## blocks. WaveformData keeps its values only as GPU textures, so the slicer reads them here.
## Seeks to the rows it needs instead of loading the whole file. Static and thread-safe.
class_name WaveformEnvelope extends RefCounted


## Read blocks [first_block, first_block + block_count) of level 0 (clamped to the file).
## Per block: `peak` is the largest |min| or |max| over the channels and `rms` the largest RMS
## over the channels. Returns `{peak, rms, first_block, block_count, base_block, sample_rate,
## frames}` or `{error}`.
static func read(path: String, first_block: int, block_count: int) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"error": "cannot open file (%s)" % error_string(FileAccess.get_open_error())}
	var head := f.get_buffer(WaveformData.HEADER_SIZE)
	if head.size() < WaveformData.HEADER_SIZE:
		return {"error": "file too short"}
	var levels := head.decode_u16(28)
	head.append_array(f.get_buffer(levels * WaveformData.LEVEL_ENTRY_SIZE))
	var info := WaveformData.parse_header(head)
	if info.has("error"):
		return info
	var channels: int = info.channels
	var width: int = info.tex_width
	var table_end: int = info.table_end
	var plane_bytes: int = info.plane_bytes
	var level_rows: PackedInt32Array = info.level_rows
	var level_blocks: PackedInt64Array = info.level_blocks
	var total_blocks: int = level_blocks[0]
	first_block = clampi(first_block, 0, total_blocks)
	block_count = clampi(block_count, 0, total_blocks - first_block)
	if f.get_length() < table_end + plane_bytes * 2 * channels:
		return {"error": "truncated planes"}
	var peak := PackedFloat32Array()
	var rms := PackedFloat32Array()
	peak.resize(block_count)
	rms.resize(block_count)
	# Level 0 rows are stored one after another, so blocks are contiguous texels.
	var first_texel: int = level_rows[0] * width + first_block
	var bytes_per := WaveformData.TEXEL_BYTES
	for ch in channels:
		f.seek(table_end + ch * 2 * plane_bytes + first_texel * bytes_per)
		var buf := f.get_buffer(block_count * bytes_per)
		if buf.size() < block_count * bytes_per:
			return {"error": "truncated planes"}
		for i in block_count:
			var o := i * bytes_per
			var p := maxf(absf(buf.decode_half(o)), absf(buf.decode_half(o + 2)))
			var r := buf.decode_half(o + 4)
			if ch == 0:
				peak[i] = p
				rms[i] = r
			else:
				peak[i] = maxf(peak[i], p)
				rms[i] = maxf(rms[i], r)
	return {
		"peak": peak,
		"rms": rms,
		"first_block": first_block,
		"block_count": block_count,
		"base_block": info.base_block,
		"sample_rate": info.source_sample_rate,
		"frames": info.frames,
	}
