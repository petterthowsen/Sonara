# Split at Playhead, Inspector Fades and Audio Editing Fixes — Requirements

First of four audio-editing specs (059 quick wins, 060 slicing, 061 clip export, 062 audio view
in the clip editor). This one has no engine work.

## Problem

Cutting audio by hand is slow: the only way to split a clip is the Split entry in the clip context
menu, which cuts where the menu was opened. Fades (spec 058) can only be set by dragging the
handles in the arranger; the inspector shows no fade values and offers no way to type one. Two
defects make the existing tools unreliable: the left piece of a split or trimmed clip keeps a
fade-out that now ends at the cut, and the Cancel button of the export dialog does not stop the
export.

## Scope

| | |
|---|---|
| Subsystem | Godot |
| Touches real-time audio thread | no |
| Adds or changes an OSC message | no |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | no — the new hotkey is a new entry in the existing hotkey bindings; no migration |

## Requirements

### Split at playhead

### REQ-001 — Split at playhead action

WHEN the user triggers the Split at Playhead action in the arranger, the arranger shall split every
target clip instance (REQ-002) at the playhead position into two instances of the same clip, as one
undo step.

- **Acceptance:** model test: an instance at ticks 0–3840 with the playhead at 960 becomes two
  instances 0–960 and 960–3840 of the same clip; the right piece's clip offset is 960 ticks
  larger; one undo restores the single instance.
- **Example:** audio clip of 4 beats, playhead on beat 2 → pieces of 1 and 3 beats that play back
  identically to the unsplit clip.

### REQ-002 — Split targets

The Split at Playhead action shall target the selected clip instances that the playhead lies
strictly inside. IF no selected instance qualifies, THEN it shall target every instance the
playhead lies strictly inside on the selected tracks (never on unselected tracks), and IF there are none of those either, THEN
it shall do nothing and record no undo step.

- **Acceptance:** model test covering the three cases: selected clip under the playhead;
  nothing selected but a selected track with a clip under the playhead; playhead on a clip edge
  (no split, no undo step).

### REQ-003 — Works for every clip kind and state

The Split at Playhead action shall split audio and MIDI clips, looped clips and reversed clips with
the same result as the context menu's Split at the same tick.

- **Acceptance:** model test: for a looped MIDI instance and a reversed audio instance, the
  pieces equal the ones the context-menu Split produces at that tick.

### REQ-004 — Split position is the playhead as it is

The Split at Playhead action shall cut at the playhead's tick at the moment of the key press,
without grid snapping, whether or not the transport is playing.

- **Acceptance:** model test: playhead at tick 1001 with a 1/4 grid → cut at 1001.

### REQ-005 — Selection after a split

WHEN a split produced pieces, the arranger shall select both pieces of every split instance, so a
further split elsewhere inside the same original clip needs no new selection.

- **Acceptance:** model test: after one split the selection holds both pieces; moving the
  playhead into the right piece and splitting again yields three instances.

### REQ-006 — Hotkey

The Split at Playhead action shall be a rebindable hotkey action in the arranger context with the
default key S, listed in the hotkey settings.

- **Acceptance:** UI test: the action is registered with default chord S; pressing S in the
  arranger with a target splits it. Live: S does nothing while a text field has focus.

### REQ-012 — Clicking a clip places the playhead

WHEN the user clicks a clip in the arranger without a modifier key and without dragging, WHILE the
transport is stopped, the arranger shall move the playhead to the grid-snapped click position, in
addition to selecting the clip. WHILE the transport is playing, the click shall only select.

- **Acceptance:** UI test: a plain click at the x of tick 1000 on a clip with a 1/4 grid sets the
  playhead to 960 when stopped and leaves it alone when playing; a Shift or Ctrl click and a drag
  leave it alone.
- **Example:** click a clip where the cut should be, press S → the clip is split there.

### Fades in the inspector

### REQ-007 — Fade fields

WHILE one or more audio clip instances are selected, the clip inspector shall show a Fade in and a
Fade out field holding the fade length as time (milliseconds below one second, seconds from one
second up).

- **Acceptance:** UI test: an instance with a fade-in of 480 ticks at 120 BPM shows "250 ms".
- **Example:** fade-out of 1.5 s shows "1.50 s".

### REQ-008 — Editing a fade from the inspector

WHEN the user commits a value in a fade field, the clip inspector shall set that fade on every
selected audio clip instance as one undo step, accepting a number with an optional `ms` or `s`
unit (a bare number means milliseconds), and limiting the result the same way a fade handle drag
is limited.

- **Acceptance:** model test: entering `100` gives a 100 ms fade; `0.5 s` gives 500 ms; a value
  longer than the clip is limited to the clip; undo restores all instances.

### REQ-009 — Fade fields follow the model

WHEN a fade of a selected instance changes by any other means (handle drag, undo, split), the clip
inspector shall update the fade fields. WHILE the selected instances have different values, the
field shall show the inspector's usual mixed-value state.

- **Acceptance:** UI test: `set_fades` on the selected instance changes the field text.

### Fixes

### REQ-010 — A cut edge has no fade

WHEN a clip instance is split, or shortened by a range operation (Trim, range clear, range cut),
the arranger shall leave no fade on any edge created by the cut: the piece left of a cut has no
fade-out and the piece right of a cut has no fade-in. Fades on untouched edges are kept, and undo
restores the original fades.

- **Acceptance:** model test: an instance with fade-in 100 and fade-out 200 ticks split in the
  middle gives a left piece with (100, 0) and a right piece with (0, 200); undo gives (100, 200).
  Same check for a range clear through the middle and for the context-menu Split.

### REQ-011 — Export Cancel stops the export

WHEN the user presses Cancel in the export dialog while an export runs, the export dialog shall
stop the export, leave no partial file behind, and return to its idle state.

- **Acceptance:** Godot test: pressing Cancel during a running job sends the cancel message for
  that job. Live: cancel a long export; the progress stops within a second, no output file
  exists, transport controls work again.

## Non-functional

- **Compatibility:** projects and settings load unchanged. A user who already bound S to another
  action keeps their binding; the new action then starts unbound.

## Out of scope

- A razor / scissors mouse tool, or any other cursor tool mode. Splitting is select, place the
  playhead, press the key.
- Splitting notes in the clip editor with the same key (the audio view gets it in spec 062).
- Fade curve shapes and crossfades (out of scope in spec 058 too).
- Clamping fades when a clip is shortened by dragging its edge (the engine already shrinks them
  for playback).

## Open questions

None. Resolved 2026-12-21: a plain click on a clip moves the playhead while stopped (REQ-012);
with nothing selected the split applies to the selected tracks only (REQ-002).
