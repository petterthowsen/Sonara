# Audio Clip Fades and Normalize — Requirements

## Problem

Audio clips (sound effects, one-shots, recordings) can't be faded: every clip starts and stops at
full level, which clicks on hard cuts and makes sound design slow. The clip instance model already
stores fade-in and fade-out lengths (saved in projects and carried through DAWproject import and
export), but the engine ignores them and the arranger neither shows nor edits them, so an imported
project with fades plays without them. There is also no quick way to bring a quiet clip up to full
level without guessing a gain value.

## Scope

| | |
|---|---|
| Subsystem | both |
| Touches real-time audio thread | yes — the audio clip render applies the fade gain per frame |
| Adds or changes an OSC message | yes — one new instance message for the fade lengths |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | no — `fade_in_ticks` / `fade_out_ticks` are already saved; no migration |

## Requirements

### Normalize

### REQ-001 — Normalize action

WHEN the user picks Normalize in the clip context menu with audio clips selected, the arranger
shall set each selected audio clip instance's gain so that the loudest sample of its whole source
file reaches 0 dBFS and no louder, as one undo step.

- **Acceptance:** model test: a clip whose source peaks at 0.5 (−6.02 dB) gets gain +6.02 dB
  (within 0.05 dB) and a gain that never pushes the peak above 1.0; undo restores the old gain.
- **Example:** two selected clips peaking at −12 dBFS and −3 dBFS → gains +12 dB and +3 dB.

### REQ-002 — Normalize limits

The arranger shall clamp a normalized gain to the clip gain range (−60 dB to +24 dB), and IF a
source file is silent or its peak data isn't available yet, THEN it shall leave that clip's gain
unchanged.

- **Acceptance:** model test: a source peaking at −40 dBFS gets +24 dB; a silent source keeps
  its gain.

### REQ-003 — Normalize availability

The clip context menu shall show Normalize only when every selected clip is an audio clip, and
disable it while none of them has peak data.

- **Acceptance:** UI test: hidden for a MIDI selection, shown for an audio selection.

### Fades — playback

### REQ-004 — Fade-in and fade-out playback

WHILE an audio clip instance plays inside its fade-in or fade-out region, the audio clip render
shall scale the instance by a fixed fade curve that runs from silence at the clip's start edge to
full level at the fade-in end, and from full level at the fade-out start to silence at the clip's
end edge. Fade lengths are measured from the instance edges on the timeline, so trimming, looping
and reverse don't move them.

- **Acceptance:** engine unit test: a constant clip with a 100 ms fade-in renders 0 at the first
  frame, rising monotonically to full level at 100 ms; a fade-out falls to 0 at the last frame.

### REQ-005 — Smooth and sample-accurate fades

The audio clip render shall compute the fade gain per frame from the playhead position including
its fractional tick, so a fade has no audible stepping, and a playhead that starts inside a fade
(seek, loop wrap) shall start at that fade's gain.

- **Acceptance:** engine unit test: consecutive frames of a 5 ms fade differ by less than
  1/100 of full scale; a render starting at the fade's midpoint starts at the midpoint gain.

### REQ-006 — Overlapping fades

IF the fade-in and fade-out together are longer than the instance, THEN the audio clip render
shall shorten both in proportion so they meet without overlapping.

- **Acceptance:** engine unit test: a 1 s instance with 0.8 s fades on both ends peaks at the
  midpoint and is silent at both edges.

### REQ-007 — Fades in export

Exports shall render audio clip fades exactly like playback.

- **Acceptance:** export a project with a faded clip; the rendered file shows the fade.

### Fades — arranger

### REQ-008 — Fade handles

The timeline clip shall show a small square fade handle in its top-left corner (fade-in) and
top-right corner (fade-out) of an audio clip WHILE the pointer is over the clip or that fade is
longer than zero. The handle sits at the fade's end on the timeline (the clip corner when the fade
is zero). The rest of each clip edge keeps resizing the clip. MIDI clips show no fade handles.

- **Acceptance:** UI test: a handle exists for an audio clip on hover and for a clip with a fade
  set; pressing the edge below the handle starts a resize, not a fade drag.

### REQ-009 — Dragging a fade

WHEN the user drags a fade handle horizontally, the arranger shall change that fade's length live
(heard in playback), clamped between zero and the instance length minus the other fade, and commit
it as one undo step on release.

- **Acceptance:** model test: a drag past the opposite fade stops at it; undo restores the old
  length in one step.

### REQ-010 — Fade time tooltip

WHILE the pointer hovers a fade handle or drags it, the arranger shall show the fade length as
time in the floating value tooltip, in milliseconds under one second and seconds above
("Fade in 120 ms", "Fade out 1.25 s"), computed through the tempo map.

- **Acceptance:** UI test of the label formatting; live: tooltip follows the handle during a drag.

### REQ-011 — Fade shape on the clip

The timeline clip shall draw each fade's curve over the waveform, so a fade is visible without
hovering.

- **Acceptance:** live: a clip with fades shows the curves; zero fades draw nothing.

### REQ-012 — Fades survive editing

Fade lengths shall be saved and loaded with the project, sent to the engine when the project
syncs, and kept on copy, paste and duplicate (split and merge keep their existing handling).

- **Acceptance:** model test: save and load round-trip keeps both fades; `sync_to_engine` sends
  them.

## Non-functional

- **Real-time safety:** the fade gain is pure arithmetic per frame on values already in the
  instance; no allocation, locking or lookups beyond what the audio clip render does now.
- **Latency / performance:** no measurable cost for instances outside their fade regions.
- **Compatibility:** no format change. Projects that already hold fades (from DAWproject import)
  start playing them. An older engine ignores the new OSC message (clips play unfaded).

## Out of scope

- Adjustable fade curves (bending the fade line) and crossfades between overlapping clips.
- Fades on MIDI clips.
- Normalizing only the played part of a clip. The intended workflow is trim → **Audio Consolidate**
  (render what a clip plays into a new source file, like Bitwig's Consolidate) → Normalize;
  Audio Consolidate is a separate feature (Merge is MIDI-only today), tracked in #191.
- Grid snapping of fade lengths.

## Open questions

- (none — curve, tooltip units, normalize range and handle placement were decided with the user)
