# Audio View in the Clip Editor — Requirements

Fourth of four audio-editing specs (059 quick wins, 060 slicing, 061 clip export, 062 audio view
in the clip editor).

## Problem

The clip editor only understands notes. Selecting an audio clip shows an empty piano roll with the
whole note toolbar active, and double-clicking an audio clip does nothing, so audio can only be
looked at and edited at the arranger's zoom and track height. When writing notes against a
recording (a vocal, a drum loop, a sound effect to hit), the note editor shows nothing of that
audio, so lining notes up with it is guesswork.

## Scope

| | |
|---|---|
| Subsystem | Godot |
| Touches real-time audio thread | no |
| Adds or changes an OSC message | no |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | no — the reference audio choice lasts while the project is open and is not saved |

## Requirements

### Audio view

### REQ-001 — Audio clips open in the clip editor

WHEN the clip bound to the clip editor in clip mode is an audio clip, the clip editor shall show
an audio view in place of the note editor: the clip's waveform on the clip editor's time axis,
under the same ruler and clip strip. Double-clicking an audio clip in the arranger shall open it
the same way it opens a MIDI clip.

- **Acceptance:** UI test: binding an audio clip instance shows the audio view and hides the note
  editor; binding a MIDI clip afterwards shows the note editor again.

### REQ-002 — Note tools are out of the way

WHILE the audio view is shown, the clip editor shall hide or disable every control that only
applies to notes (piano keys, drum rows, note map, scale and fold toggles, note tools, note value
lanes).

- **Acceptance:** UI test: with an audio clip bound, those controls are hidden or disabled; with
  a MIDI clip bound they are back.

### REQ-003 — What the waveform shows

The audio view shall draw the clip's source file as the bound instance plays it: reversed when the
instance is reversed, scaled by the clip gain, stretched according to the stretch mode and tempo,
with left and right as two lanes for a stereo file. Content outside the instance's played range
shall be drawn dimmed, as the clip strip marks it.

- **Acceptance:** UI test: the waveform's reverse flag, gain and frames-per-pixel equal the ones
  the arranger's clip uses for the same instance at the same zoom. Live: the view matches the
  arranger clip.

### REQ-004 — Alignment

A point of the waveform shall sit at the ruler position where it is heard: within one pixel at any
zoom for a project with a constant tempo.

- **Acceptance:** model test: for an instance with a non-zero offset in each stretch mode, the
  source frame drawn at the ruler tick of the instance's start equals the frame the engine plays
  there. Live: the playhead crosses a transient when it is heard.

### REQ-005 — Zoom and scroll

The audio view shall zoom and scroll horizontally with the same gestures and limits as the note
editor, down to individual samples, and shall fill the editor's height.

- **Acceptance:** live: zooming in on a transient reaches sample level; scrolling stays smooth on
  a 10-minute file.

### REQ-006 — Playhead

The audio view shall show the playhead as the note editor does, and WHEN the user clicks in the
waveform, the clip editor shall move the playhead to that position.

- **Acceptance:** UI test: a click at the x of clip tick 960 sets the song playhead to the
  instance's song position for that tick.

### REQ-007 — Loading and missing files

WHILE the clip's waveform data is not loaded, the audio view shall say that it is loading, and IF
the source file is missing, THEN it shall say so, in place of the waveform.

- **Acceptance:** UI test: a clip without waveform data shows the loading state; a clip in the
  missing-file state shows the message.

### Editing in the audio view

### REQ-008 — Split at playhead

WHILE the audio view is shown, the Split at Playhead action (spec 059) shall split the bound
instance at the playhead, and the clip editor shall stay on the piece that contains the position
just left of the cut.

- **Acceptance:** UI test: with the playhead inside the bound instance, the action yields two
  instances and the editor stays bound to the left one.

### REQ-009 — Fade handles

The audio view shall show the bound instance's fade-in and fade-out as curves over the waveform
with a handle each, and dragging a handle shall change the fade exactly as the arranger's handle
does (same limits, same undo step, length shown while dragging).

- **Acceptance:** UI test: dragging the fade-in handle by the pixel width of 240 ticks sets
  fade-in to 240 ticks as one undo step.

### REQ-010 — Clip actions

A right-click in the waveform shall open the clip context menu for the bound instance, with Split
cutting at the clicked position.

- **Acceptance:** UI test: the menu opens bound to the instance with the clicked tick as the
  split position.

### REQ-011 — The view follows the model

WHEN the bound instance's reverse, gain, fades, offset, length, stretch mode or clip tempo change
by any means (inspector, arranger, undo), the audio view shall update.

- **Acceptance:** UI test: toggling reverse on the instance flips the view's reverse flag.

### REQ-016 — Audio tracks in track mode

WHILE the clip editor is in track mode, its track list shall list the project's audio tracks
beside the instrument tracks, and WHEN the focus track is an audio track, the clip editor shall
show the audio view on the track-mode axis (song ticks, the same ruler and clip strip) with every
audio clip instance of that track at its song position, each with its own waveform, looped
instances with their repeats as the arranger draws them, and gaps left empty. WHEN the focus
track is an instrument track, it shall show the note editor as before. In this view a click
moves the playhead (REQ-006); Split at Playhead splits the focus track's instance the playhead is
strictly inside as one "Split Clip" step, and does nothing without one; every unlooped instance
on screen has fade handles (REQ-009); a right click on an instance opens the clip menu for it and
on empty space does nothing; zoom stops at four pixels per source sample of the track's most
permissive instance. Entering track mode from an audio clip shall keep that clip in view;
leaving it shall open an audio clip of the focus track in clip mode. Clip mode is unchanged.

- **Acceptance:** model test: the track-mode layout places several instances at their song ticks
  and a looped one as one entry per pass. UI test: an audio focus track shows the audio view and
  an instrument focus track the note editor; split targets only the instance strictly around the
  playhead; the menu and fades act on the instance under the pointer; toggling track mode from an
  audio clip keeps it at the same screen x; the view's tick 0 is under the ruler's (no ruler
  offset). Live: switch focus between an audio and an instrument track; split, fade and the
  menu on a track with several clips.

### Reference audio behind notes

### REQ-012 — Reference audio picker

WHILE the note editor is shown, the clip editor's toolbar shall offer a Reference audio choice:
None (default) or one of the project's audio tracks. The choice shall last while the project is
open and is not saved with the project. In clip mode for a clip with several instances, the
background is aligned to the instance the editor is bound to.

- **Acceptance:** UI test: the picker lists None and every audio track; it is not shown in the
  audio view.

### REQ-013 — Waveform behind notes

WHILE a reference audio track is chosen, the note editor shall draw that track's audio clips
behind the notes and the grid lines, dimmed, as a single summed waveform across the full height of
the note area, at the positions where they play in the song. It applies in clip mode and in track
mode, and the waveform never takes mouse input.

- **Acceptance:** model test: for a MIDI instance starting at song tick 3840 and an audio instance
  starting at 4800, the waveform starts 960 ticks into the note editor's clip-mode axis. UI test:
  clicking on the waveform area still creates or selects notes.

### REQ-014 — Reference audio follows changes

WHEN clips on the reference track are moved, trimmed, added or removed, or the reference track is
deleted, the note editor shall update the background; a deleted track resets the choice to None.

- **Acceptance:** UI test: moving the audio instance by 480 ticks moves the background by the
  same amount; deleting the track clears it.

### REQ-015 — Reference audio does not slow the note editor

The note editor shall keep its rule that scrolling does no per-note or per-clip work: with a
reference track holding 200 clips, scrolling and zooming stay as smooth as without it.

- **Acceptance:** `test_clip_editor_performance` extended with a reference track stays within its
  existing budget.

## Non-functional

- **Compatibility:** projects load unchanged. MIDI clip editing is untouched when no reference
  audio is chosen.

## Out of scope

- Several audio tracks at once in the audio view (track mode shows the focus track only), and
  automation lanes under the audio view (see design.md, "Track mode").
- A range selection inside the waveform with delete / silence / crop.
- Clip gain envelopes, and dragging gain in the view (the inspector has gain).
- Moving the slice dialog (spec 060) into the audio view, and editing slice markers by hand.
- Any audio in the reference background other than audio tracks (instrument output, the full
  mix).
- Waveform accuracy across tempo changes inside a clip beyond what the arranger's clip shows.

## Open questions

None. Resolved 2026-12-21: the reference audio choice is not saved with the project; a shared
clip aligns to the bound instance (REQ-012). Added 2026-12-21 after the live check: audio tracks
in track mode (REQ-016), moved out of "Out of scope".
