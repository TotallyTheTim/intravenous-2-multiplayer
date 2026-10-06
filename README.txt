Intravenous 2 - Online Co-op  v{{VERSION}}
=========================================

Play Intravenous 2 together with a Steam friend. One player hosts and plays the level as usual; the other
joins as a second player in the host's game.

Requirements
------------
- Intravenous 2 on Steam (tested with version 1.4.12HF3).
- BOTH players install this mod, the same version. A different version is refused when joining.

Install
-------
1. Open the game folder: Steam > Library > Intravenous 2 > right-click > Manage > Browse local files.
2. If there is no "mods" folder there, create it.
3. Extract this zip into "mods", so you get:  Intravenous 2\mods\coop\files\main.lua
4. Start the game. The main menu now has a "Multiplayer" button.

Uninstall: delete the "mods\coop" folder.

How to play
-----------
Host:  Multiplayer > Host game, then load a level as usual (Continue, Savefiles, ...).
Join:  start the game, Multiplayer > Join friend, pick the host from the list (it shows Steam friends who
       are in Intravenous 2 right now; press Refresh if the host isn't listed yet).
       You load straight into the host's game, next to the host.
"Invite friends" opens the Steam overlay so you can message a friend; they then use Join friend.

Good to know
------------
- The host's game is the real one: enemies, damage, deaths, doors, saving and level changes follow the host.
- If you die, you watch your friend. A cutscene or the level exit brings you back next to them.
- If both die, the host presses R (or F9 for the last quicksave); the joiner follows automatically.
- Cutscenes are the host's: when the host triggers one, the joiner is brought to the scene, and the host
  clicks through the dialogue and makes the choices (the joiner sees the same lines). Each player still
  picks their own loadout.
- Downed teammate: stand on them and pick "Revive" (E). It takes 3 s and costs you half your max health
  for the rest of the level, so every revive makes you easier to kill.
- A cyan line by your player points to your teammate; it turns into a dot on them when they're on screen.
- Only the host can save. Reset, quickload and the next level are the host's call; the joiner follows.
- When the host loads a save or a level, the joiner loads the same one at the same time and waits on its
  loading screen ("waiting for the host to continue") until the host presses a key.
- Leaving: Multiplayer > Leave. If the host quits, the joiner returns to the main menu.

Troubleshooting
---------------
- No "Multiplayer" button: check the folder layout above (mods\coop\files\main.lua).
- Friend not in the Join list: they must be hosting and show as "In-Game: Intravenous 2" in Steam.
- F8 shows a debug overlay with connection status and errors; include a screenshot of it in bug reports.
- Bug reports: also attach coop_log.txt from %APPDATA%\intravenous2 (both players' if you can).

Credits
-------
Mod by TotallyTheTim. Built with Claude Code (Anthropic's Claude) as an AI pair programmer.
Intravenous 2 by Ivan Kotomin / Hyperstrange. This mod contains no game files.
