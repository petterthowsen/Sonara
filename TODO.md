# TODO

The backlog now lives in GitHub Issues (petterthowsen/Sonara): `gh issue list`.

## Assistant / MCP: disabled tracks (feedback from testing spec 064)

A disabled track stops being processed, but its devices stay loaded, so enabling one is instant and costs no memory.
Every check must include disabled parent groups and folders (`ItemVisibility.track_disabled` / `channel_disabled`).

- [x?] Overview (`get_project_context`, prompt context) and `read_section`: no rows for disabled tracks; one line naming them all, e.g. `Disabled (silent): Violins1-Harmonics, Cellos-Harmonics, … (30)`.
- [x?] `list_tracks`, `list_channels`, `list_project`, `list_devices`, `list_automation`: only name disabled ones by default, full rows with `include_disabled`; `hidden: true` for hidden tracks (hidden tracks still play).
- [x?] `write_section`, `write_clip`, `create_clip`, `place_clip`: write the notes anyway and warn that the track is disabled and silent.
- [x?] `analyze`: name channels that are silent because they're disabled.
- [x?] `get_device`, `list_devices`: mark devices on a disabled track. Their ranges and keyswitches are still accurate.
- [x?] `set_mixer`: add an `enabled` option, which also works in a `changes` batch, and on a folder without a mixer channel.
- [x?] Disabled track names keep working everywhere they're accepted today.

## MCP: older-protocol clients don't notice a Sonara restart

Sonara hands out no `Mcp-Session-Id` in the legacy `initialize` era, so after a restart a client keeps its old tool list until it reconnects.
- [ ] Maybe: issue a session id per Sonara run and answer unknown ids with 404, so clients initialize again and fetch the tool list. It might not explain the stale `analyze` / `set_mixer` options seen in testing, which were probably copies kept by the client conversation.
