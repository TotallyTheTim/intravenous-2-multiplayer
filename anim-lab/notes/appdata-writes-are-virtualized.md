---
name: appdata-writes-are-virtualized
description: "Files written to %APPDATA% from Claude's own PowerShell/Bash tools are invisible to the game; run installers through the Terminal panel instead"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 6148c3d0-c14e-40fc-80ca-df74b241de06
  modified: 2026-12-11T21:09:58.440Z
---

Writing into %APPDATA% (e.g. `%APPDATA%\intravenous3_borderline`) with Claude's PowerShell/Bash tools lands in a private copy only the Claude desktop app sees. The game (a normal process) never sees it. Reads of the game's own files still pass through, which hides the problem.

**Why:** On 2026-12-11 the IV3 mod loader (and the original 0.1.27 package) looked broken for an hour: `main.lua` and probe files "installed" fine but the game never ran them. The same install run via `run_in_terminal` worked at once (`um_log.txt` showed `mods: ok=true`).

**How to apply:** Anything that must write to %APPDATA% / %LOCALAPPDATA% or HKCU for a game to read (install.ps1, install-mod.ps1, uninstall.ps1 for IV3) goes through `mcp__terminal__run_in_terminal`, not Bash/PowerShell. Writes under Program Files (the game's `mods\` folder) are fine from the tools. Related: [[iv3-mod-base]].
