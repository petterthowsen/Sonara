# Track Visibility Actions — Design

Implements [requirements.md](./requirements.md).

## Context

- `Godot/editor/track_list/TrackVisibility.gd`: static service with every set-wide visibility rule.
  `show_all`, `apply_preset`, `toggle_group`, `show_only` and `show_branch` all end in `_execute`, which
  makes one history entry from a `VisibilityStateCommand` and, if needed, a preset switch.
  `hidden_changes(project, ids)` returns null when nothing changes. `capture` returns the sorted hidden IDs.
- Visibility is set per *target* (`target_of`): the linked channel, or the track itself. In
  `hidden_changes` a target is hidden when *any* of its tracks is in the ID list, so with a shared
  channel the kept set must be built from targets, as `show_only` does.
- `Godot/data/ItemVisibility.gd`: `track_disabled` (cascaded), and the arranger's `show_disabled` flag in
  `Project.arranger_view`.
- `Godot/data/Track.gd`: `clip_instances`. `Godot/data/ClipInstance.gd`: `start_ticks`, `get_end_ticks()`.
- `Godot/editor/Editor.gd`: `get_time_range()`, `has_loop_selection()` (a range with start and end),
  `playhead_ticks`, `_handle_visibility_hotkey()`.
- `Godot/editor/MainMenu.gd`: `_view_menu` is cleared and refilled by `_rebuild_view_menu()` on open.
- `Godot/arranger/Arranger.gd`: `_on_ruler_context_menu_requested()` refills `_ruler_menu` on open.
- `Godot/input/HotkeyActions.gd`: the action list. `Godot/input/Hotkeys.gd`: `show_hint(text, owner)` and
  `clear_hint(owner)` drive the help bar's one-off line.

## Approach

Everything that decides visibility goes into `TrackVisibility`, next to the existing rules, and is
tested headless. `Editor.run_visibility_action(id)` is the single dispatcher used by hotkeys, View menu
and ruler menu; it supplies the range or playhead and shows messages.

**Content.** One predicate, `has_clip_in(track, start, end)`:
`instance.start_ticks < end and instance.get_end_ticks() > start`. A position is the range
`[tick, tick + 1)`, so no separate rule is needed.

**Kept targets.** Collect the targets of matching tracks and all their ancestors. The show-only actions
hide every track whose target is not kept. Hide Tracks Without Content uses those IDs plus `capture()`.

**Blank check.** Before executing, test whether any track would be listed with the proposed hidden IDs:
no track in its parent chain is in the IDs, and it is not `ItemVisibility.track_disabled` unless
`arranger_view.show_disabled` is on. If none, return false and do nothing.

**Previous visibility.** `Project` gets one plain, unsaved field. `_execute` fills it in just before a
change, when its `remember` argument is true and `visibility` is not null. The rule:

1. If `capture(project)` equals the stored focus result, keep the stored previous state (REQ-008).
   Otherwise store the current hidden IDs and active preset (index and name) as previous.
2. After executing, a focus action stores `capture(project)` as the focus result. Any other remembered
   change clears it.

`restore_previous` swaps: it captures the current state, applies the stored one through `_execute` with
`remember` false, then stores the captured one. It leaves the focus result alone, so switching back to a
focused view and focusing again still keeps the original. Undo does not touch the memory; when undo
already returned to the remembered state, there is simply nothing to restore (REQ-009).

Rejected: searching the undo history for the last visibility command. It would tie the feature to
history limits and redo clearing, and could not restore without also undoing later edits. Also rejected:
storing the previous state in `VisibilityPresets`, because its `snapshot()`/`restore()` is part of undo.

## Thread and ownership

Not applicable: Godot main thread only, no engine work.

## Data and protocol changes

No OSC messages, settings or saved keys. In memory only, on `Project`:

```gdscript
## Spec 065: what Restore Previous Visibility goes back to. Not saved.
## {} or {hidden: Array[int], preset_index: int, preset_name: String}
var previous_visibility: Dictionary = {}
## Hidden IDs left by the last focus action, or null. See TrackVisibility._remember.
var focus_visibility: Variant = null
```

New and changed functions in `TrackVisibility`:

| Function | Notes |
|---|---|
| `has_clip_in(track, start, end) -> bool` | the overlap rule |
| `show_only_with_content(project) -> bool` | false = would blank the arranger, nothing done |
| `show_only_with_content_in(project, start, end) -> bool` | same |
| `show_only_with_content_at(project, tick) -> bool` | calls `_in(tick, tick + 1)` |
| `hide_without_content(project) -> bool` | same return |
| `can_restore_previous(project) -> bool` | a state is stored and differs in hidden IDs (existing tracks only) or preset |
| `restore_previous(project) -> bool` | false when there is nothing to restore |
| `apply_hidden_set`, `_execute` | gain `remember` and `focus` arguments |
| `show_only` | focus action when it isolates; plain set-wide change when it shows all again |
| `show_branch` | passes `remember = false` |

An action whose result equals the current state returns true and records nothing.

`Editor.run_visibility_action(id: String)` takes the hotkey action IDs:

| ID | Label |
|---|---|
| `visibility_show_all` (exists) | Show All Tracks |
| `visibility_restore_previous` | Restore Previous Visibility |
| `visibility_show_content` | Show Only Tracks With Content |
| `visibility_show_content_range` | Show Only Tracks With Content in Selected Range |
| `visibility_show_content_playhead` | Show Only Tracks With Content at Playhead |
| `visibility_hide_empty` | Hide Tracks Without Content |

Messages, shown with `Hotkeys.show_hint` and cleared by a restartable one-shot 4 s `Timer`:

- no range: "Select a time range first (Ctrl+drag on the ruler)"
- blank check failed, per action:
  - Show Only Tracks With Content: "No tracks to show: no enabled track has clips"
  - … in Selected Range: "No tracks to show: no enabled track has clips in the selected range"
  - … at Playhead: "No tracks to show: no enabled track has clips at the playhead"
  - Hide Tracks Without Content: "Nothing hidden: no visible track has clips"

They are also logged, because the help bar can be turned off.

## File-by-file change list

| File | Change |
|---|---|
| `Godot/data/Project.gd` | the two unsaved fields |
| `Godot/editor/track_list/TrackVisibility.gd` | functions above |
| `Godot/input/HotkeyActions.gd` | five actions after `visibility_show_all`: group `View`, context `global`, `defaults: []`, `help: false`, a description |
| `Godot/editor/Editor.gd` | `run_visibility_action`, message helper, `_handle_visibility_hotkey` uses the dispatcher |
| `Godot/editor/MainMenu.gd` | Track Visibility submenu, enabled state refreshed on open |
| `Godot/arranger/Arranger.gd` | range item in the ruler menu, disabled like Loop Selected Region |
| `Godot/tests/test_visibility_actions.gd` (new) | headless tests |
| `CHANGELOG.md` | lines under Unreleased / Added |

`_view_menu.clear()` keeps submenu nodes, so the submenu is created once in `_ready` and re-added with
`add_submenu_node_item` on each rebuild. Give it an ID clear of the panel indices and the 1000–1003 range.

## Migration and compatibility

Nothing is persisted. Old and new builds read each other's projects unchanged.

## Test plan

- **Godot:** `Godot/tests/run_all.sh visibility_actions` — REQ-001 to 005, 007 to 011 and 013 on the
  fixture from the requirements, plus: two tracks sharing one channel where only one has content (both
  stay visible), a group with clips and empty children, and a remembered preset that was deleted.
- **Regression:** `Godot/tests/run_all.sh visib track_list hotkey help_bar`, then the full suite.
- **Live:** menus, greyed-out states, hotkey messages (REQ-006, REQ-012).

## Risks

| Risk | Mitigation |
|---|---|
| Shared channel hides a track with content | build the kept set from targets; dedicated test |
| Remembering changes existing 047 behavior | memory is written beside the command, never in it; existing tests must pass unchanged |

## Open questions

None.
