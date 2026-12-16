---
name: iv3-mod-base
description: "IV3 (Intravenous 3 Borderline) mod base in iv3-modbase/: IV3-only loader + install-mod scripts derived from the user's IV2 Multiplayer package"
metadata:
  node_type: memory
  type: project
  originSessionId: 6148c3d0-c14e-40fc-80ca-df74b241de06
  modified: 2026-12-11T21:10:02.010Z
---

`iv3-modbase/` is the user's old IV2 Multiplayer loader package (iv3-0.1.27) cut down to IV3-only: no IV2 import, no coop/pvp mods, `hello_mod` template, `install.bat` / `install-mod.bat` / `uninstall.bat`. Decision 2026-12-11: IV3-only. Verified working in the real game (IV3 v1.9.0, Steam, appid 4890770) once installed via the Terminal panel.

**Why:** the user wants a base to install future mods into IV3 with universal-modder (UM plugin).

**How to apply:** loader log is `%APPDATA%\intravenous3_borderline\um_log.txt`; test bridge is opt-in via `um_bridge.on`. See [[appdata-writes-are-virtualized]] for how to run the scripts. IV3 runs via `steam://rungameid/4890770` (the bare exe exits).
