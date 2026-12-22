# Track Visibility Actions — Tasks

Implements [design.md](./design.md).

Legend: `[ ]` open · `[x?]` implemented, not verified · `[x]` verified

## Phase 1 — visibility service

- [x] **T-001** [REQ-001, 002, 003, 004, 005, 010, 011] Content actions with the blank check.
  - _Files_: `Godot/editor/track_list/TrackVisibility.gd`, `Godot/tests/test_visibility_actions.gd` (new)
  - _Output_: the four content functions, with tests including shared channels and groups
  - _Verify_: `Godot/tests/run_all.sh visibility_actions visibility_presets`
  - _Depends on_: —

- [x] **T-002** [REQ-007, 008, 009, 010] Remember and restore the previous visibility.
  - _Files_: `Godot/data/Project.gd`, `Godot/editor/track_list/TrackVisibility.gd`,
    `Godot/tests/test_visibility_actions.gd`
  - _Output_: `can_restore_previous`, `restore_previous`, `remember`/`focus` handling in `_execute`
  - _Verify_: `Godot/tests/run_all.sh visib track_list` (existing 047 tests unchanged)
  - _Depends on_: T-001

## Phase 2 — UI

- [x] **T-003** [REQ-006, 013] Hotkey actions, `Editor.run_visibility_action` and help bar messages.
  - _Files_: `Godot/input/HotkeyActions.gd`, `Godot/editor/Editor.gd`,
    `Godot/tests/test_visibility_actions.gd`
  - _Output_: five rebindable actions, one dispatcher
  - _Verify_: `Godot/tests/run_all.sh visib hotkey help_bar`
  - _Depends on_: T-002

- [x] **T-004** [REQ-006, 009, 012] View > Track Visibility submenu and the ruler menu item.
  - _Files_: `Godot/editor/MainMenu.gd`, `Godot/arranger/Arranger.gd`
  - _Output_: both menus call `run_visibility_action`; items grey out as required
  - _Verify_: scripts compile in the full test run; behavior is checked in T-006
  - _Depends on_: T-003

## Phase 3 — docs and convergence

- [x] **T-005** [REQ-all] Changelog, full test run, and a check of the diff against every requirement.
  - _Files_: `CHANGELOG.md`
  - _Output_: Added lines for the content actions and Restore Previous Visibility
  - _Verify_: `Godot/tests/run_all.sh` passes; any gap is added here as a new task
  - _Result_: changelog written and diff checked against the requirements. The full run was 340 of
    345: `test_modulators_ui`, `test_note_values_preserved`, `test_track_drop` and
    `test_value_controls` fail the same way on a clean copy of `HEAD`; `test_midi_clip_inspector`
    failed one timing assertion under load and passed three times on its own.
    Those five were fixed in `aeac8c4`. A full run on Godot 4.7 (2026-12-22, 5 jobs) then passed 344
    of 345; `test_harmony_generators` missed its 100 ms speed limit under load (126 ms) and passed
    three times on its own.
  - _Depends on_: T-004

## Phase 4 — live verification

- [x] **T-006** [REQ-006, 009, 012, 013] Check in the running app (user).
  - _Files_: —
  - _Output_: markers updated here
  - _Verify_: in a project with empty tracks: run each View > Track Visibility item; range items are grey
    without a range, in the View and ruler menus; Restore is grey in a fresh project; bind a hotkey to
    the range action and press it without a range → message in the help bar that disappears; show only
    at two playhead positions in a row, then Restore → the original tracks are back; mixer strips follow
  - _Depends on_: T-005
