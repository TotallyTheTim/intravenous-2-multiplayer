IV3 MOD BASE
============
The mod loader from the IV2 Multiplayer package for Intravenous 3: Borderline, with the IV2 campaign import and the
coop / pvp / pvp_tiles2 mods removed. What is left installs IV3's own (dormant) mod loader and lets you add mods.

NEEDS: Intravenous 3: Borderline through Steam. No admin rights needed. Nothing of the game is copied.

INSTALL THE BASE (once; also to update)
1. Close IV3. Double-click install.bat. (Windows may warn: it's a plain PowerShell script you can read.)
2. Start IV3. %APPDATA%\intravenous3_borderline\um_log.txt should contain
   "mods: ok=true ... dirs=hello_mod". hello_mod is a template and smoke test; remove it with
   install-mod.bat -Remove hello_mod

ADD / REMOVE A MOD
  install-mod.bat <folder or .zip>      folder = <name>\metadata (JSON) + <name>\files\main.lua
  install-mod.bat -Remove <name>
Close IV3 first. Mod names: letters, digits, _ and - only.

WRITE A MOD
Copy mods\hello_mod. main.lua runs in a sandbox; mapEditor:getMapConfigFileData("boot.lua").G gives the game's
globals (UM_LOG("text") writes to um_log.txt).

TEST BRIDGE (off by default)
Create an empty um_bridge.on in %APPDATA%\intravenous3_borderline: the loader then runs um_cmd.lua from there every
0.5 s and writes um_cmd_out.txt. It runs any Lua put in that file, so delete um_bridge.on when done.

UNINSTALL
uninstall.bat removes the link, the loader and every mod installed through these scripts. Saves and IV3 stay.
Don't delete the umbase folder by hand: it holds a link to your game folder.

WHAT IT CHANGES (in %APPDATA%\intravenous3_borderline unless noted)
- main.lua + iv3_orig_main.lua: the loader and the fallback copy of IV3's own main.lua.
- umbase\: a link to your IV3 folder, and manifest.txt (what to remove on uninstall).
- <IV3 game folder>\mods\<name>: installed mods.
Tested on IV3 1.9.0. A newer IV3 logs a warning (um_log.txt); mods still load.
Derived from the IV2 Multiplayer package iv3-0.1.27. Unofficial; not affiliated with the developers.
