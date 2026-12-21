# Audio Clip Slicing — Requirements

Second of four audio-editing specs (059 quick wins, 060 slicing, 061 clip export, 062 audio view
in the clip editor).

## Problem

A recording or generated file often holds several sounds in a row: takes of a sound effect, hits
of a drum loop, phrases with pauses. Separating them today means placing every cut by hand. There
is no way to cut a clip where the sound starts, or to remove the silence between sounds.

## Scope

| | |
|---|---|
| Subsystem | Godot (detection runs on the waveform peak data the UI already loads) |
| Touches real-time audio thread | no |
| Adds or changes an OSC message | no |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | no — the last-used slice settings are internal UI state in the config; no migration |

## Requirements

### Entry and preview

### REQ-001 — Slice action

The clip context menu shall offer Slice… WHEN every selected clip is an audio clip, enabled once
the waveform data of at least one of them that is not looped is loaded. Choosing it shall open the
slice dialog for the selected instances; looped instances and instances without waveform data are
left untouched, and the dialog says how many were skipped.

- **Acceptance:** UI test: hidden for a MIDI selection; shown for an audio selection; disabled
  when the only audio instance is looped.

### REQ-002 — Two modes

The slice dialog shall offer two modes: Strip silence (keep the sounding parts, drop the silence
between them) and Split at transients (cut at every detected onset, keep everything).

- **Acceptance:** UI test: both modes are selectable and each shows its own settings.

### REQ-003 — Preview

The slice dialog shall show the waveform of the first selected instance's played part with a
marker at every cut it would make and, in Strip silence mode, the removed parts dimmed, and shall
show the number of pieces that Apply would create across all selected instances. WHEN a setting
changes, the preview and the count shall update without the user confirming anything.

- **Acceptance:** UI test: changing the threshold changes the reported piece count. Live: markers
  sit on the visible starts of the sounds.

### Detection

### REQ-004 — Strip silence detection

In Strip silence mode the slicer shall treat a stretch as silence when the level stays below the
threshold for at least the minimum silence time, and shall keep each remaining sounding part,
extended by the pre-roll before it and the release time after it (never past a neighbouring part
or the instance's edges). Sounding parts shorter than the minimum sound time shall be dropped.

Settings and defaults: Threshold −48 dBFS (range −90 to −6), Minimum silence 100 ms, Minimum sound
20 ms, Pre-roll 5 ms, Release 50 ms.

- **Acceptance:** model test on synthetic peak data: three 200 ms bursts at −6 dBFS separated by
  500 ms of digital silence give exactly three parts, each starting 5 ms before and ending 50 ms
  after its burst (within 2 ms).
- **Example:** a 10 ms click at −20 dBFS with Minimum sound 20 ms → dropped.

### REQ-005 — Transient detection

In Split at transients mode the slicer shall place a cut at each onset: a sudden rise in level
relative to the level just before it. Sensitivity (0–100 %, default 50 %) sets how large the rise
must be; Minimum spacing (default 50 ms) is the shortest distance between two cuts. Higher
sensitivity never yields fewer cuts on the same material.

- **Acceptance:** model test on synthetic peak data: four decaying hits 250 ms apart give three
  cuts, each within 2 ms of a hit's start; with Minimum spacing 300 ms it gives one cut fewer per
  skipped hit; sensitivity 0 % yields no more cuts than 100 %.

### REQ-006 — What is analysed

The slicer shall analyse exactly the part of the source file that the instance plays, as it plays:
it honours the instance's offset, length, reverse and stretch mode, and ignores clip gain (the
threshold refers to the level in the file).

- **Acceptance:** model test: an instance that plays only the second half of a file gets no cut
  from sounds in the first half; a reversed instance's cuts mirror those of the forward one.

### REQ-007 — Cut accuracy

The slicer shall place cuts within 2 ms of the detected position and shall not snap them to the
grid.

- **Acceptance:** covered by the tolerances in REQ-004 and REQ-005.

### Applying

### REQ-008 — Apply

WHEN the user presses Apply, the arranger shall replace each selected instance with its pieces as
one undo step. Every piece is an instance of the same clip on the same track, at the timeline
position where that part played before, with the original instance's gain, reverse and mute. No
audio file is written or changed.

- **Acceptance:** model test: after Apply, playing the pieces covers the same source frames at
  the same ticks as before (minus the removed silence); one undo restores the original instance.

### REQ-009 — Edge fades

Edges created by a cut shall get a fade of the Edge fade length (default 5 ms, 0 = none, limited
to half the piece). In Strip silence mode both edges of every piece get it. In Split at transients
mode only the piece ending at a cut gets it (a fade-out); the piece starting at a cut starts
unfaded, so the attack of the sound is untouched. The original instance's fade-in stays on the
first piece's start and its fade-out on the last piece's end.

- **Acceptance:** model test: three pieces from an instance with fades (100, 200) ticks → first
  piece fade-in 100, last piece fade-out 200; inner edges carry the Edge fade length on both
  sides in Strip silence mode and on the fade-out side only in Split at transients mode.

### REQ-010 — Close gaps

WHERE Close gaps is enabled in Strip silence mode (default off), the arranger shall place the
pieces one directly after another, starting at the original instance's start.

- **Acceptance:** model test: three parts of 200 ms with 500 ms gaps → three pieces back to back
  starting at the original start tick.

### REQ-011 — Nothing to do, too much to do

IF the settings produce no cut for any selected instance, THEN the slice dialog shall disable
Apply and say so. IF they produce more than 1000 pieces in total, THEN it shall disable Apply and
ask for less sensitive settings.

- **Acceptance:** UI test: a silent-free clip in Strip silence mode disables Apply; a threshold
  that yields over 1000 pieces disables Apply with the message.

### REQ-012 — Remembered settings

The slice dialog shall open with the mode and settings last applied.

- **Acceptance:** UI test: apply with Threshold −30, reopen → Threshold −30.

## Non-functional

- **Performance:** for a 10-minute source file the preview updates within 300 ms of a setting
  change and the UI stays responsive while it computes.
- **Compatibility:** projects load unchanged; sliced clips are ordinary clip instances.

## Out of scope

- Detecting tempo or beats, or quantising the pieces to the grid.
- Slicing to MIDI or to a sampler / drum machine (one pad per slice).
- Writing each piece to its own file (that is clip export, spec 061) and Audio Consolidate (#191).
- Snapping cuts to zero crossings; the edge fade covers clicks.
- Looped instances.
- Editing individual markers by hand in the dialog (the audio view of spec 062 is the place for
  manual cuts).

## Open questions

None. The defaults in REQ-004 and REQ-005 are starting values to tune on real material after the
first live test.
