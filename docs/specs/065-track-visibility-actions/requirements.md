# Track Visibility Actions — Requirements

## Problem

Large projects have many tracks that are empty, or silent in the part being worked on. Spec 047 added
the Track List, per-track toggles and visibility presets, and left the content-based actions for
"phase 2". Today, showing only the tracks that matter for a section means toggling them by hand, and
after a "show everything" or "show only" the earlier arrangement of hidden tracks can only be reached
through undo, which also undoes any edits made since.

## Scope

| | |
|---|---|
| Subsystem | Godot |
| Touches real-time audio thread | no |
| Adds or changes an OSC message | no |
| Changes a persisted format (`config.json`, `.sonara`, `assets.json`) | no. New hotkey actions use the existing Hotkeys registry; the previous visibility is not saved |

## Terms

- **Content**: a track has content when it holds at least one clip on the timeline. Muted clips count.
  Automation alone does not.
- **Content in a range**: a clip overlaps `[start, end)`. A clip that ends exactly at the start, or
  starts exactly at the end, does not count. **At a position** means a clip starts at or before the
  position and ends after it.
- **Matching track**: a track that has content by the definition the action uses.
- **Kept track**: a matching track, or a folder/group with a matching track anywhere inside it. A
  group's own clips do not make its empty children kept.
- **Focus action**: Show Only Tracks With Content (all three forms), Hide Tracks Without Content, and
  the Track List's Shift-click "show only this branch" (spec 047 REQ-009).
- **Set-wide change**: any focus action, Show All Tracks, or applying, stepping or combining presets.
  Toggling, painting or context-menu hiding of individual tracks, and showing a branch, are not.

Test fixture used below: top-level tracks A and D, folder F containing B and C. A has a clip in bars
1–4 (ending exactly at bar 5), B has a clip in bars 5–8, C and D are empty.

## Requirements

### REQ-001 — Show only tracks with content

WHEN the user runs Show Only Tracks With Content, the editor shall make every kept track visible and
hide every other track.

- **Acceptance:** headless test: with A hidden → A, F and B visible; C and D hidden.

### REQ-002 — Show only tracks with content in the selected range

WHEN the user runs Show Only Tracks With Content in Selected Range, the editor shall do the same,
matching only clips that overlap the arranger's time range.

- **Acceptance:** headless test: range bars 5–8 → only F and B visible. Range bars 4–5 → A, F and B visible.

### REQ-003 — Show only tracks with content at the playhead

WHEN the user runs Show Only Tracks With Content at Playhead, the editor shall do the same, matching
only clips at the playhead position.

- **Acceptance:** headless test: playhead exactly at the start of bar 5 → only F and B visible.

### REQ-004 — Hide tracks without content

WHEN the user runs Hide Tracks Without Content, the editor shall hide every track that is not kept and
leave all other tracks' visibility unchanged.

- **Acceptance:** headless test: with A hidden → C and D become hidden and A stays hidden.

### REQ-005 — Never blank the arranger

IF one of the actions in REQ-001 to REQ-004 would leave no track listed in the arranger, THEN the editor
shall change nothing and show a short message in the help bar. A disabled track counts as listed only
while Show Disabled Tracks is on.

- **Acceptance:** headless test: range over empty bars → no track changes, no undo step. Only disabled
  tracks match and Show Disabled Tracks is off → same.

### REQ-006 — Selected range is required

WHILE the arranger has no time range with both a start and an end, the range action shall be greyed out
in menus, and its hotkey shall change nothing and show a message asking for a range.

- **Acceptance:** live check of both menus and the hotkey.

### REQ-007 — Restore previous visibility

WHEN the user runs Restore Previous Visibility, the editor shall bring back the hidden tracks and the
active preset as they were before the last set-wide change, and remember the state it replaced, so
running it again switches back.

- **Acceptance:** headless test: hide D, Show All, restore → only D hidden. Restore again → all visible.
- Tracks created since are shown. Tracks deleted since are ignored. If the remembered preset was
  deleted, moved or renamed since, no preset becomes active.
- Edits made to the project since are not affected.

### REQ-008 — Focus actions in a row keep the original state

WHILE the current visibility is the untouched result of a focus action, a further set-wide change shall
not replace the remembered previous state.

- **Acceptance:** headless test: hide D, show only at playhead, move, show only at playhead, restore →
  only D hidden. Same with Show All as the last step before restore.
- If the user toggled a track by hand after the focus action, the next set-wide change remembers that
  adjusted state instead.

### REQ-009 — Nothing to restore

WHILE there is no remembered state, or it equals the current one, Restore Previous Visibility shall be
greyed out in the menu and its hotkey shall change nothing. The remembered state lasts until the project
is closed.

- **Acceptance:** headless test: a new project reports nothing to restore, also after an undone action.

### REQ-010 — Undo

Each action, including Restore Previous Visibility, shall be one undo step. An action that changes
nothing shall add no undo step.

- **Acceptance:** headless test: one recorded command per action; undo gives back the exact prior state.

### REQ-011 — One-shot

The actions shall apply once. Later edits, playback and playhead movement shall not change visibility.

- **Acceptance:** headless test: after REQ-001, adding a clip to hidden D leaves D hidden.

### REQ-012 — Where the actions are

The View menu shall have a Track Visibility submenu with Show All Tracks, Restore Previous Visibility
and the four content actions. The ruler's context menu shall offer the range action. WHILE no project is
open, the submenu's items shall be greyed out.

- **Acceptance:** live check.

### REQ-013 — Hotkeys

The Hotkeys registry shall have a rebindable action in the View group for each of the four content
actions and Restore Previous Visibility, with no default binding. They shall work while the Track List
is hidden. Show All Tracks keeps Ctrl+0 and its behavior: it shows everything.

- **Acceptance:** headless test: the five actions exist, are global and have no defaults.

## Non-functional

- **Performance:** one view refresh per action, as in spec 047.
- **Compatibility:** none affected. Nothing new is saved in the project.

## Behavior kept as it is

- Disabled and hidden stay separate. The actions never enable or disable tracks, and whether a disabled
  track is listed is still decided by Show Disabled Tracks.
- Hidden is shared by arranger and mixer, so mixer strips follow. Channels without a track (plain
  buses, master) are never touched.
- While Show Hidden Tracks is on, hidden tracks stay listed and dimmed.
- Focus actions leave the active preset active; it shows as modified (`*`) until saved or reset.

## Out of scope

- A live filter that follows edits or the playhead.
- Show only selected tracks and invert visibility (named in spec 047 as phase 2 ideas).
- A menu on right-clicking empty timeline space; that gesture still clears the range.
- Acting on the position that was right-clicked in the ruler; use the playhead action.
- Counting automation as content. Assistant/MCP tools for these actions.
- Saving the remembered previous state in the project.

## Open questions

None.
