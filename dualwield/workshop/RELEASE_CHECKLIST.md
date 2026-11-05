# Akimbo | Dual Wield Pistols: Workshop release checklist

Version in `files/main.lua`: **0.7.13** (2026-11-04). Build: `python package.py` -> `dist/dualwield/` +
`dist/IV2-DualWield-0.7.13.zip` (with `INSTALL.txt`). Uploaded public 2026-11-04: Workshop item 3833590735 (https://steamcommunity.com/sharedfiles/filedetails/?id=3833590735).

## 1. Open before a public upload

- [ ] **Game-derived art: decide on permission.** `dualwield_akimbo.png` (the animations) and `dualwield_icons.png`
  (the HUD and loadout icons) are built from Intravenous 2's own sprites, so uploading them redistributes edited
  game art. Options:
  - Ask the developer, or check their modding / Workshop policy. Mods that ship edited game sprites are common, and
    the game has an official Workshop, but get a yes or a written policy first.
  - Build the frames **at runtime** from the game's own atlas: the mod would ship only recipes (quads, offsets,
    masks and Tim's own drawn pixels as a diff). Big job: `tools/pack_sprites.py` would have to emit recipes.
- [ ] **In-game HUD and loadout screenshots: still missing.** Take them and add them as extra images:
  - the bottom-left icon with the two interlocked guns, for 3-4 pistols;
  - the loadout with the Dual Wield slot.
  The old `test_shots/r1_loadout_akimbo_slot.png` is from 0.2 and shows the old "AKIMBO" name and icon.
- [ ] Version bump for every build that goes out: `VERSION` in `files/main.lua`.

Done in 0.7.8: no art from other mods anywhere. Modded pistols use the P89's two-gun loadout icons (game art);
the HUD draws the modded gun's own icon twice at runtime, so nothing of theirs ships.
`dualwield_icons_modded.*` and its generation are gone. The old 0.7.6 zip and the 0.7.7 local zip still contain
those icons: don't post them anywhere.

## 2. Lint: `um publish check`

`um publish check dualwield` (from `iv2-coop/`, last run 2026-11-04 on 0.7.6): no leaked keys, no `.env`, no
decompiler fingerprints; one README WARN (the Workshop page and `INSTALL.txt` cover it). With `--game` it reports
false positives against this mod's own deployed copy in `<game>/mods/dualwield`. The lint can't see the
game-derived sprites (the game's assets are packed inside `intravenous2.exe`), so section 1 stays open.

## 3. Workshop page

- **Title:** `Akimbo | Dual Wield Pistols` (from `metadata`).
- **Description:** `workshop/workshop_description.txt` (Steam BBCode). `workshop.py` sends it on the first upload only.
- **Preview (thumbnail):** `workshop/preview_512.png` (512x512, under 1 MB).
- **Extra image:** `workshop/gifs/07_guns.gif`, plus the screenshots from section 1.
- **Tags:** pick on the page (for example Weapons).
- **Visibility:** upload as private first, check the page, then make it public.

## 4. Upload (Tim decides when)

`python workshop.py` is a dry run (builds, writes `dist/workshop_item.vdf`); `python workshop.py --upload "note"`
uploads. Settings in `dualwield/.env` (never commit).

**SteamCMD logs your Steam client out ("Session Replaced"). Don't upload while you're playing, and restart Steam
afterwards.**

## 5. After the upload

- Subscribe on a clean install (move `<game>/mods/dualwield` away first) and check that the slot shows up.
- Commit the release with a detailed changelog (one line per change: symptom + new behaviour).
