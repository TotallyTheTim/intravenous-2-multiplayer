# IV3 mod installer: plan (draft, nothing built yet)

## Goal
Use universal-modder (UM) on Intravenous 3: Borderline (IV3), starting from the user's own helper package
`IV3_IV2Multiplayer_iv3-0.1.27.zip`. Strip out the shipped mods (coop, pvp, pvp_tiles2) and keep the part that
lets us drop mods into IV3 later.

## What the package is (read from the zip, nothing run)
- `install.ps1` / `uninstall.ps1` (+ .bat): no admin needed. Finds IV3 (and IV2) via Steam libraries, reads IV3's own
  `main.lua` out of the exe, writes the loader into `%APPDATA%\intravenous3_borderline`, copies `mods\*` into
  `<IV3 folder>\mods`. Writes `iv2port\manifest.txt` so uninstall knows what to remove.
- `loader/main.lua` (the "helper"): runs IV3's real main.lua, turns on IV3's dormant mod loader, loads mods from
  (1) IV3 `mods\`, (2) save-folder `mods\`, (3) the installer's IV3 folder. Logs to `iv2port_log.txt`.
  Also has an agent bridge: runs `iv2port_cmd.lua` every 0.5 s and writes `iv2port_cmd_out.txt`.
- Mod format: `mods/<name>/metadata` (JSON title + description) and `mods/<name>/files/main.lua`.
- IV2-specific parts of the loader: mounts IV2's exe, registers IV2 actors/maps/campaigns, patches for IV2 content
  on IV3. These are only needed for IV2 content.

## State of this machine
- IV3 found: `C:\Program Files (x86)\Steam\steamapps\common\Intravenous 3 Borderline`.
- IV2 not found in the default Steam library. The package needs it as it is.
- `%APPDATA%\intravenous3_borderline` doesn't exist yet: the package was never installed here.
- UM plugin is installed. Its fal MCP server fails to connect (no `FAL_KEY`); only needed for generated art/audio.

## Steps
1. **Recon (UM `game-recon`)**: confirm the IV3 version, engine (LOVE/Lua, exe with a zip appended), loader route,
   save folder. Check `knowledge/` field notes for IV3. Output: `MODDING_PLAN.md`.
2. **Extract the zip** into its own new folder here (e.g. `base/`), untouched, as a reference copy.
3. **Cut the mods**: delete `mods/coop`, `mods/pvp`, `mods/pvp_tiles2`. Keep `mods/` as an empty folder, plus
   one tiny hello-world mod as a template and smoke test.
4. **Slim the installer/loader** (depends on the decision below): rename it away from "IV2 Multiplayer", drop the
   hard-coded `$NICE` mod names, and make install/uninstall handle whatever is in `mods/`.
5. **Add an "install a mod" path**: a script (`install-mod.ps1 <folder-or-zip>`) that validates
   `metadata` + `files/main.lua`, copies it into IV3's `mods\`, records it in the manifest. A matching remove command.
6. **Test in the real game (UM `game-automation`)**: install the base, launch IV3, check the log shows
   `mods: ok=true` and the template mod's marker, then uninstall and confirm IV3 is back to stock.
7. **Docs**: short README: how to install a mod, how to write one, and how to uninstall.

## Decisions needed
1. **Keep the IV2 campaign import?** Option A: IV3-only (drop the IV2 mounts/registration, no IV2 needed, smallest).
   Option B: keep it (needs IV2, adds IV2 content).
2. **Is the existing `pvp_tiles2`/coop source in `coop/`, `pvp/` meant to be reused later**, or is this repo a fresh start?
3. **Any first mod to install** once the base works, or just the template?

## Risks
- The loader replaces IV3's `main.lua` in the save folder. An IV3 update can move hooks (the loader warns above
  tested version 1.9.0).
- Installer links folders with junctions; never delete `iv2port\` by hand.

## Status (2026-12-11)
Decision 1: IV3-only. Built in `iv3-modbase/`: IV3-only loader, `install`/`uninstall`/`install-mod` (+ .bat),
shared `common.ps1`, `hello_mod` template, README. coop/pvp/pvp_tiles2 and the IV2 import are gone.
Static checks done (PowerShell parses). NOT yet run: install into the real IV3, launch, check `um_log.txt`
(plan steps 1 and 6). The test bridge is now opt-in (`um_bridge.on`).

## Test results (2026-12-11, later)
Cause of the earlier "loader ignored" failure: writes to %APPDATA% from Claude's PowerShell/Bash tools are virtualized
(the game never saw them). Run the scripts through the Terminal panel / by double-click.
Verified in the real game (IV3 v1.9.0): install -> `um_log.txt` `mods: ok=true`, `hello_mod loaded`;
install-mod hello2 -> `loaded=2 dirs=hello2,hello_mod`; `-Remove hello2` -> folder and manifest entry gone;
uninstall -> game `mods\` empty and save folder back to the game's own files; reinstall -> base in place.
Bug found and fixed: single existing mod + new name concatenated in the manifest ("hello_modhello2").
