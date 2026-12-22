# Assistant Tools, Round Two — Requirements

## Problem

A long composing session over the MCP server showed where the assistant's tools fall short. It
can create automation lanes but not write them (#101). `analyze` always renders from bar 1, so
late in a song the client times out; the render then carries on and retries queue behind it. The
assistant can't tell which file it is editing or whether it is saved, and can't move the work to
a new file. It can't cue playback for the user, and rebalancing a mix takes one call and one undo
step per channel.

## Scope

| | |
|---|---|
| Subsystem | Godot (assistant tools and MCP server) |
| Touches real-time audio thread | no |
| Adds or changes an OSC message | no (`/render/analyze` already takes a pre-roll, `/render/cancel` exists) |
| Changes a persisted format | no |

All tools are available to the built-in assistant and to MCP clients alike.

## Requirements

### Automation

**REQ-001 — Write automation.** WHEN asked, the assistant shall write points for one parameter of
a track over a time range in real units, creating the lane if it is missing and replacing only the
points inside the range, as one undo step.
- **Acceptance:** `[[1, -60], [5, 0]]` on Volume of a track without the lane gives a lane with two
  points at bars 1 and 5; one undo removes the lane.

**REQ-002 — All or nothing.** IF any point is invalid, THEN the call shall report every invalid
point and change nothing.

**REQ-003 — Round trip.** Positions and values listed by `list_automation` shall be accepted by
the write as they are, and give the same points, also after a time signature change.

### Analysis

**REQ-004 — Short pre-roll.** WHERE a pre-roll in bars is given, `analyze` shall render from that
many bars before the range instead of from the song start, and its result shall say that notes held
since before the pre-roll are missing. Without it, it renders from the song start as today.

**REQ-005 — Cancel.** WHEN an MCP client disconnects or cancels its request, or the user stops the
built-in assistant, a running analysis shall stop.
- **Acceptance:** after the client gives up, a second `analyze` starts within a second or two.

**REQ-006 — Abandoned calls don't run.** IF a client gives up on a call that is still waiting for
its turn, THEN that call shall not run. A project edit that has already started shall finish.

**REQ-007 — Progress.** WHILE an analysis runs for a client that asked for progress, the MCP
server shall send it increasing progress notifications, then the result. Clients that did not ask
get a single JSON response as before.

### Project file

**REQ-008 — File and saved state.** The project overview (both the MCP one and the built-in
assistant's prompt) and `list_project` shall state the project's file path, whether it has unsaved
changes, and whether it is a new project (never saved, or opened from the startup template).

**REQ-009 — Save As.** WHEN asked, the assistant shall save the project under a new name in the
projects folder, and Sonara shall carry on in that file. The previous file keeps its last saved
content.

**REQ-010 — Never overwrite.** IF the name is already taken or is not a plain file name, THEN the
save shall be refused and nothing written.

**REQ-011 — Tool edits count as changes.** WHEN an assistant or MCP tool call changes a saved
project, Sonara shall treat it as having unsaved changes (today a single call on a clean project
does not, so quitting discards it without asking).

### Playback and mixer

**REQ-012 — Transport.** WHEN asked, the assistant shall play from a bar, move the playhead, or
stop. IF a render is running, THEN it shall refuse with that reason.

**REQ-013 — Batch mixer changes.** `set_mixer` shall accept changes for several channels in one
call, as one undo step, and change nothing if any of them is invalid.

## Non-functional

- **Compatibility:** existing calls to `analyze` and `set_mixer` keep working unchanged. Both MCP
  protocol eras stay supported.
- **Tests** open no sockets and make no sound.

## Out of scope

- Undoing the assistant's own last call (needs history refactoring; later).
- Plain save over the current file, saving outside the projects folder, opening projects.
- Curved or LFO automation shapes; automation of modulators.
- Returning audio to the client.
- Playing a range and stopping at its end.

## Open questions

None.
