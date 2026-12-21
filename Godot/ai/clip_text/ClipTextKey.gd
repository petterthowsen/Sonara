# ClipTextKey.gd
# Key / scale-degree labels and drum lane names for clip text.
class_name ClipTextKey extends RefCounted


const TIER_VEL: Array[int] = [0, 17, 30, 43, 56, 69, 82, 95, 108, 121]

const _DRUM_PITCH: Dictionary = {
	"KICK": 36, "BD": 36, "BASS": 36, "KICK1": 36, "KICK2": 35,
	"SNARE": 38, "SD": 38, "SN": 38, "SNARE2": 40,
	"SIDE": 37, "RIM": 37, "CLAP": 39,
	"HAT": 42, "HH": 42, "CHH": 42, "CLOSED": 42,
	"PHAT": 44, "OHAT": 46, "OH": 46, "OPEN": 46,
	"FLOOR": 41, "FLOOR2": 43, "TOM": 45, "TOM2": 47, "TOM3": 48, "TOM4": 50,
	"CRASH": 49, "CRASH2": 57, "RIDE": 51,
}

const _DRUM_LABEL: Dictionary = {
	35: "KICK2", 36: "KICK", 37: "RIM", 38: "SNARE", 39: "CLAP", 40: "SNARE2",
	41: "FLOOR", 42: "HAT", 43: "FLOOR2", 44: "PHAT", 45: "TOM", 46: "OHAT",
	47: "TOM2", 48: "TOM3", 49: "CRASH", 50: "TOM4", 51: "RIDE", 57: "CRASH2",
}


## Velocity 1–9 → default tier curve. 0 or out of range → 100.
static func tier_to_velocity(tier: int) -> int:
	if tier < 1 or tier > 9:
		return 100
	return TIER_VEL[tier]


## Nearest dynamic tier (1–9) for a MIDI velocity.
static func velocity_to_tier(velocity: int) -> int:
	var best := 7
	var best_d := 999
	for t in range(1, 10):
		var d: int = absi(velocity - TIER_VEL[t])
		if d < best_d:
			best_d = d
			best = t
	return best


## Parse `Cmin`, `Gmaj`, `F# dorian`, `Bb Harmonic Minor`, `C phrygian_dominant`: a root plus any
## catalogue scale (id or label) or alias (`m`, `min`, `aeolian`, `maj`, `ion`); a bare root is
## major. Empty dict if unknown. See `make` for the fields.
static func parse_key(text: String) -> Dictionary:
	var s := text.strip_edges().replace("♯", "#").replace("♭", "b")
	if s.is_empty():
		return {}
	# Root may include #/b: C, F#, Bb
	var root := ""
	var rest := s
	if s.length() >= 2 and (s[1] == "#" or s[1] == "b" or s[1] == "B"):
		if s[1] != "B" or s.to_lower().begins_with("bb"):
			root = s.substr(0, 2)
			rest = s.substr(2)
		else:
			root = s.substr(0, 1)
			rest = s.substr(1)
	else:
		root = s.substr(0, 1)
		rest = s.substr(1)
	var semi := Midi._note_name_to_semitone(root)
	if semi < 0:
		return {}
	var type_id := _scale_from_text(rest)
	# A root written with an accidental names the key signature: Gbmaj in flats, A#min in sharps.
	var named := 1 if root.substr(1).to_lower() == "b" else (0 if root.substr(1) == "#" else -1)
	var key := make(semi, type_id, named)
	key["label"] = root + str(key.quality)
	return key


## The key for a root pitch class and a MusicalScale type id, or {} for no scale. Fields: root,
## type_id, quality (`maj`, `min`, `dorian`, `mixolydian`, else the type id), intervals, label
## (`Bb Dorian`) and names (12 pitch-class spellings, see `spellings`). `flats` 1 or 0 forces the
## signature's direction; -1 lets the scale decide.
static func make(root: int, type_id: String, flats: int = -1) -> Dictionary:
	var scale := MusicalScale.make(root, type_id)
	if scale.is_none():
		return {}
	var quality: String = {"major": "maj", "natural_minor": "min", "dorian": "dorian", "mixolydian": "mixolydian"}.get(scale.type_id, scale.type_id)
	return {
		"root": scale.root, "type_id": scale.type_id, "quality": quality,
		"intervals": MusicalScale.intervals_for(scale.type_id), "label": scale.display_name(),
		"names": spellings(scale, flats),
	}


## Pitch-class names (index 0–11) for a key. Notes of the scale follow its key signature
## (MusicalScale.uses_flats: all flats or all sharps, as the piano roll spells the key); notes
## outside the scale are named by their degree from the root (b2, b3, b6, b7 flat; #4 sharp).
## White keys are always plain letters, so every name parses back with Midi.note_name_to_midi.
## `force_flats` 1 or 0 overrides the signature's direction (a root spelled Gb or A#).
static func spellings(scale: MusicalScale, force_flats: int = -1) -> Array[String]:
	var flats := scale.uses_flats() if force_flats < 0 else force_flats == 1
	var pcs := scale.pitch_classes()
	var out: Array[String] = []
	for pc in 12:
		var flat: bool
		if pcs.has(pc):
			flat = flats
		else:
			flat = degree_label(pc, {"root": scale.root}).begins_with("b")
		out.append((Midi.FLAT_NOTE_NAMES if flat else Midi.NOTE_NAMES)[pc])
	return out


## Catalogue type id for the text after a root (`min`, `dorian`, ` Harmonic Minor`). Unknown
## text keeps the old rule: starting with `m` is minor, anything else major.
static func _scale_from_text(text: String) -> String:
	var q := text.strip_edges().to_lower().replace("_", " ").replace("-", " ")
	while q.contains("  "):
		q = q.replace("  ", " ")
	if q in ["", "maj", "major", "ion", "ionian"]:
		return "major"
	if q in ["m", "min", "minor", "aeol", "aeolian"]:
		return "natural_minor"
	var compact := q.replace(" ", "")
	for t in MusicalScale.TYPES:
		if compact == str(t.id).replace("_", "") or compact == str(t.label).to_lower().replace(" ", "").replace("-", ""):
			return str(t.id)
	if q.begins_with("dor"):
		return "dorian"
	if q.begins_with("mix"):
		return "mixolydian"
	if q.begins_with("maj") or q.begins_with("ion"):
		return "major"
	if q.begins_with("min") or q.begins_with("aeol"):
		return "natural_minor"
	return "natural_minor" if q.begins_with("m") else "major"


## Scale-degree token (`1`, `b3`, `#4`) for a MIDI pitch in this key.
static func degree_label(midi_note: int, key: Dictionary) -> String:
	if key.is_empty() or not key.has("root"):
		return ""
	var pc: int = posmod(midi_note - int(key.root), 12)
	var names := {
		0: "1", 1: "b2", 2: "2", 3: "b3", 4: "3", 5: "4",
		6: "#4", 7: "5", 8: "b6", 9: "6", 10: "b7", 11: "7",
	}
	return str(names.get(pc, ""))


## Pitch name in the key's spelling (`Bb3` in Bb minor, `A#3` in B major); sharps with no key.
## A key without `names` (built by hand) uses the degree rule for every note.
static func pitch_name(midi_note: int, key: Dictionary = {}) -> String:
	if key.has("names"):
		@warning_ignore("integer_division")
		return str(key.names[posmod(midi_note, 12)]) + str((midi_note / 12) - 2)
	var deg := degree_label(midi_note, key)
	if deg.begins_with("b"):
		return _flat_name(midi_note)
	return Midi.midi_to_note_name(midi_note)


## Resolve a lane token: `Bb3`, `b7`, `C3`, `KICK`, or `36`. -1 on failure.
static func parse_pitch(token: String, key: Dictionary = {}, hint_octave: int = 3) -> int:
	var s := token.strip_edges()
	if s.is_empty():
		return -1
	if not key.is_empty() and _is_degree_token(s):
		return _degree_to_midi(s, key, hint_octave)
	if s.is_valid_int():
		var n := s.to_int()
		return n if n >= 0 and n <= 127 else -1
	var drum: int = int(_DRUM_PITCH.get(s.to_upper(), -1))
	if drum >= 0:
		return drum
	var midi := Midi.note_name_to_midi(s)
	if midi >= 0:
		return midi
	return _degree_to_midi(s, key, hint_octave)


## Default GM-ish drum lane label, or a pitch name.
static func drum_label(midi_note: int, overrides: Dictionary = {}) -> String:
	if overrides.has(midi_note):
		return str(overrides[midi_note])
	if _DRUM_LABEL.has(midi_note):
		return str(_DRUM_LABEL[midi_note])
	return Midi.midi_to_note_name(midi_note)


## Core empty-drum lanes (KICK / SNARE / HAT).
static func default_drum_pitches() -> Array[int]:
	return [36, 38, 42]


## Infer a GM drum MIDI note from a pad or sample name. -1 if unknown.
static func guess_drum_note(text: String) -> int:
	var s := _normalize_drum_text(text)
	if s.is_empty():
		return -1
	var padded := " %s " % s
	# Longer / more specific phrases first so "open hat" is not just HAT.
	var phrases: Array = [
		["HI HAT CLOSED", 42], ["CLOSED HI HAT", 42], ["CLOSED HIHAT", 42],
		["HIHAT CLOSED", 42], ["CLOSED HAT", 42], ["CHH", 42],
		["HI HAT OPEN", 46], ["OPEN HI HAT", 46], ["OPEN HIHAT", 46],
		["HIHAT OPEN", 46], ["OPEN HAT", 46], ["OHAT", 46], ["PHAT", 44],
		["SIDE STICK", 37], ["RIMSHOT", 37], ["RIM", 37],
		["KICK 2", 35], ["KICK2", 35], ["SNARE 2", 40], ["SNARE2", 40],
		["FLOOR TOM", 41], ["SPLASH", 55], ["CRASH", 49], ["RIDE", 51],
		["CLAP", 39], ["SNARE", 38], ["BASS DRUM", 36], ["KICK", 36], ["BD", 36],
		["HI HAT", 42], ["HIHAT", 42], ["HAT", 42], ["TOM", 45],
	]
	for pair in phrases:
		if padded.contains(" %s " % str(pair[0])):
			return int(pair[1])
	var compact := s.replace(" ", "")
	return int(_DRUM_PITCH.get(compact, -1))


## Uppercase, treat `_` / `-` as spaces, collapse repeats.
static func _normalize_drum_text(text: String) -> String:
	var s := text.strip_edges().to_upper()
	s = s.replace("_", " ").replace("-", " ").replace(".", " ")
	while s.contains("  "):
		s = s.replace("  ", " ")
	return s.strip_edges()


static func _is_degree_token(token: String) -> bool:
	var s := token.strip_edges().to_lower()
	return s in [
		"1", "2", "3", "4", "5", "6", "7",
		"b2", "b3", "b5", "b6", "b7",
		"#1", "#2", "#4", "#5", "#6",
	]


static func _flat_name(midi_note: int) -> String:
	const FLATS: Array[String] = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
	var pc := posmod(midi_note, 12)
	@warning_ignore("integer_division")
	var octave := (midi_note / 12) - 2
	return FLATS[pc] + str(octave)


static func _degree_to_midi(token: String, key: Dictionary, hint_octave: int) -> int:
	if key.is_empty() or not key.has("root"):
		return -1
	var s := token.strip_edges().to_lower()
	var acc := 0
	if s.begins_with("b"):
		acc = -1
		s = s.substr(1)
	elif s.begins_with("#"):
		acc = 1
		s = s.substr(1)
	if s.is_empty() or not s.is_valid_int():
		return -1
	var deg := s.to_int()
	if deg < 1 or deg > 7:
		return -1
	# Diatonic steps from the major-degree table, then apply accidental.
	const MAJOR_OFF: Array[int] = [0, 0, 2, 4, 5, 7, 9, 11]
	var off: int = MAJOR_OFF[deg] + acc
	var pc: int = posmod(int(key.root) + off, 12)
	var midi := (hint_octave + 2) * 12 + pc
	return clampi(midi, 0, 127)
