# Clip Export — Requirements

Third of four audio-editing specs (059 quick wins, 060 slicing, 061 clip export, 062 audio view
in the clip editor). Relates to issue #49 (bounce tracks and clips to audio).

## Problem

Export writes one range of the project as a master file and per-channel stems. Producing a set of
sound effects means one file per clip, which today takes one export per clip with every other clip
muted by hand. Exported files also can't be normalized, reduced to mono or trimmed, which game
sound effects usually need.

## Scope

| | |
|---|---|
| Subsystem | both |
| Touches real-time audio thread | no — isolation is applied by the offline render worker around each block; the clip render shared with the audio callback is unchanged |
| Adds or changes an OSC message | yes — the export start message gains the clip isolation and per-file options |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | no — the last-used export settings are internal UI state in the config; no migration |

## Requirements

### Entry

### REQ-001 — Export clips from the arranger

The clip context menu shall offer Export clips… for any clip selection; choosing it shall open the
export dialog set to export the selected clip instances.

- **Acceptance:** UI test: the entry exists for audio, MIDI and mixed selections and opens the
  dialog in clip mode with those instances.

### REQ-002 — Clip mode in the export dialog

The export dialog shall offer Selected clips as a source beside the existing mix and stems export,
disabled while no clip is selected, and shall state how many files it will write.

- **Acceptance:** UI test: with three selected clips the dialog reports three files.

### What is rendered

### REQ-003 — One file per clip instance

In clip mode the export shall write one audio file per selected clip instance, covering that
instance's time range on the timeline plus the tail (REQ-006).

- **Acceptance:** engine test: two instances of 1 s and 2 s give two files of those lengths plus
  the tail.

### REQ-004 — Isolation

Each clip file shall contain only what that one clip instance produces: every other clip instance
is silent for that file, including others on the same track, and nothing that sounded before the
instance's start (held notes, reverb or delay tails of earlier clips) is in it. A selected instance
that is muted shall be exported as if it were not.

- **Acceptance:** engine test: two overlapping instances on one track exported separately each
  equal the export of a project holding only that instance; a clip that follows a loud clip
  through a long reverb starts from silence.

### REQ-005 — Effects choice

The export dialog shall offer three levels for clip mode, defaulting to the third:

1. **Clip only** — the clip as placed (gain, fades, reverse, stretch mode), with no devices.
   Available WHILE every selected clip is an audio clip.
2. **Track effects** — the clip through its track's channel (devices, fader, pan), without sends,
   buses and master.
3. **Track and master effects** — the clip as heard in the full mix: channel, sends, buses and
   the master chain.

Automation applies in levels 2 and 3 as it would at the clip's position in the song.

- **Acceptance:** engine tests: (1) Clip only of an audio instance with gain −6 dB on a channel
  with a distortion device equals the source scaled by −6 dB; (2) Track effects equals the
  channel stem of a project holding only that instance; (3) Track and master effects equals the
  master export of a project holding only that instance. UI test: Clip only is disabled when a
  MIDI clip is selected.

### REQ-006 — Tail

Clip mode shall use the dialog's existing tail settings per file (fixed length, or until silent),
with until silent on by default in clip mode.

- **Acceptance:** engine test: a clip through a reverb with until silent ends after the reverb
  has decayed, not at the clip's end.

### REQ-007 — Muted or soloed-out channels

IF a selected clip's channel is muted, or silenced by another channel's solo, in levels 2 or 3,
THEN the export dialog shall say which clips would be silent before the export starts and let the
user continue or go back.

- **Acceptance:** UI test: a selected clip on a muted channel produces the warning naming it.

### Files

### REQ-008 — Folder and file names

In clip mode the user picks a folder and an optional name prefix. Each file is named
`<prefix><clip name>.wav`; characters that are not valid in file names are replaced. A name used by one clip only is not numbered; clips
that would get the same name are all numbered in timeline order, zero-padded to the width of the
highest number (at least two digits): `Hit 01.wav`, `Hit 02.wav`, `Hit 03.wav`.

- **Acceptance:** model test: three instances of a clip named `Hit/Metal` with prefix `sfx_` give
  `sfx_Hit_Metal 01.wav`, `sfx_Hit_Metal 02.wav`, `sfx_Hit_Metal 03.wav`, in timeline order; a
  single clip named `Door` gives `sfx_Door.wav`; 120 same-named clips number `001`–`120`.

### REQ-009 — Existing files

IF any target file already exists, THEN the export dialog shall say how many would be replaced and
ask once before starting.

- **Acceptance:** UI test: with one existing target the confirmation appears and names the count;
  declining writes nothing.

### Per-file options

### REQ-010 — Normalize

WHERE Normalize is enabled (default off, target −1.0 dBFS, range −24 to 0), each exported file
shall be scaled so that its loudest sample reaches the target. A silent file is left as it is.

- **Acceptance:** engine test: a file peaking at −12 dBFS exported with target −1 peaks at
  −1.0 dBFS (within 0.05 dB).

### REQ-011 — Mono

WHERE Mono is enabled (default off), each exported file shall have one channel holding the average
of left and right.

- **Acceptance:** engine test: a source with left = 1.0 and right = 0.0 gives a one-channel file
  at 0.5.

### REQ-012 — Trim silence

WHERE Trim silence is enabled (default off), each exported file shall start at its first sample
above −60 dBFS and end after its last, keeping 1 ms before and 10 ms after.

- **Acceptance:** engine test: 100 ms silence + 200 ms tone + 300 ms silence → a file of about
  211 ms.

### REQ-013 — Options apply to every export kind

Normalize, Mono and Trim silence shall also be available for the existing master and stem export,
applied to each written file.

- **Acceptance:** engine test: a master export with Mono writes a one-channel file.

### Running

### REQ-014 — Progress and cancel

WHILE a clip export runs, the export dialog shall show which file is being written out of how many
and the overall progress. WHEN the user cancels, the export shall stop, keep the files already
finished, and leave no partial file.

- **Acceptance:** Godot test: progress for file 2 of 4 reports "2 of 4"; cancel during file 2
  leaves file 1 and no file 2.

### REQ-015 — Failure

IF a file fails to render or write, THEN the export shall stop and report which file failed and
which files were written.

- **Acceptance:** Godot test: a failure on file 2 of 3 reports file 2 and lists file 1.

### REQ-016 — Engine state is restored

WHEN a clip export ends, by completion, cancel or failure, the engine shall be in the state it had
before: playhead, mute and solo states, clip mutes and live playback are unchanged.

- **Acceptance:** engine test: state compared before and after a cancelled clip export.

## Non-functional

- **Real-time safety:** live playback behaves exactly as before; nothing is added to the code the
  audio callback runs.
- **Latency / performance:** each file renders offline, faster than real time; the fixed cost per
  file (waiting for devices, resetting them) stays under 0.5 s for a project without plugins.
- **Compatibility:** an older UI talking to a newer engine (and the reverse) still exports master
  and stems as before.

## Out of scope

- File formats other than WAV, and sample rates other than the engine's.
- Dither.
- Bounce in place and Audio Consolidate (#191, #49): putting the rendered audio back on a track.
  The isolated render built here is what they will reuse.
- Exporting a clip's sends alone, or a group/bus as the "track" of level 2.
- True-peak (inter-sample) normalizing; Normalize is sample peak.
- Loudness (LUFS) normalizing.

## Open questions

None. Resolved 2026-12-21: Track effects (level 2) excludes effects on a group bus the track
routes into; same-named files are all numbered and zero-padded (REQ-008).
