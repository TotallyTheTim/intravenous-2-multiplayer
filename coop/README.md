# Intravenous 2 – Online Co-op `v{{VERSION}}`

Play Intravenous 2 with **up to 4 players** over Steam. One player hosts, up to three friends join, and you
sneak (or shoot) through the levels together. Friends can join from the lobby before you start, or drop
straight into a level that's already running.

## Features

- **2 to 4 players.** The host sets the player limit.
- **Lobby panel.** Pick your name and colour, see who's in, and start when everyone's ready.
- **Join any time.** Friends who join mid-level spawn right next to the host.
- **Revive downed teammates.** If everyone goes down, the host restarts and the whole team comes back together.
- **Shared story.** Cutscenes, dialogue, objectives, doors, enemies and level changes stay in sync for everyone.
- **Your own loadout.** Each player picks their own gear at the start of a level.
- **Fast reloads.** Everyone loads saves, restarts and quickloads at the same time.
- **Teammate HUD.** Every teammate gets a pointer and a health bar in their own colour.
- **Version check.** A mismatched mod version is refused instead of breaking your game.

## Requirements

- Intravenous 2 on Steam (tested with version 1.4.12HF3).
- **Every player** installs this mod, the same version.

## Install

**Steam Workshop:** subscribe to the mod and restart the game.

**Manual:**
1. Open the game folder: Steam → Library → Intravenous 2 → right-click → Manage → Browse local files.
2. Create a `mods` folder there if there isn't one.
3. Extract the zip into `mods`, so you end up with `Intravenous 2\mods\coop\files\main.lua`.
4. Start the game. The main menu now has a **Multiplayer** button.

To uninstall, delete the `mods\coop` folder.

## How to play

All of this happens in the **Multiplayer** panel on the main menu.

**Hosting**
1. Set your name and colour under *Player* (or hit *Random* / *Auto*).
2. Pick *Max players* (2–4) and press **Host game**.
3. Use **Invite friends** to message friends through the Steam overlay.
4. Watch the *Lobby* fill up, then press **Done – pick a save or level** and load a level as usual
   (Continue, Savefiles, …). Everyone in the lobby loads in with you.

**Joining**
1. Set your name and colour.
2. Press **Join friend** and pick the host. The list shows Steam friends who are in Intravenous 2 right now;
   press *Refresh* if the host isn't listed yet.
3. If the host is already in a level, you load straight in next to them. Otherwise you wait in the lobby
   until the host starts.

**Leaving:** Multiplayer → **Leave session**. If the host quits, everyone else returns to the main menu.

## Good to know

- **The host's game is the real one.** Enemies, damage, saving and level changes follow the host.
- **Only the host saves.** Restart (R), quickload (F9) and the next level are the host's call; everyone follows.
- **Dying:** you spectate a teammate. A cutscene or the level exit brings you back.
- **Reviving:** stand on a downed teammate and pick *Revive* (E). It takes 3 seconds and halves your max
  health for the rest of the level, so every revive makes you easier to kill.
- **Everyone down:** the host presses R (or F9 for the last quicksave) and the whole team comes back.
- **Cutscenes** belong to the host: everyone is brought to the scene, and the host clicks through the
  dialogue and makes the choices. If the host skips a cutscene, it's skipped for everyone.
- **Loading:** when the host loads a save or level, everyone loads it alongside them. Your loading screen
  says *waiting for the host to continue* until the host presses a key.

## Troubleshooting

| Problem | Fix |
|---|---|
| No **Multiplayer** button | Check the folder layout: `mods\coop\files\main.lua`. |
| Host not in the *Join friend* list | They must be hosting and show as *In-Game: Intravenous 2* on Steam. Press *Refresh*. |
| "version mismatch" when joining | Everyone needs the same mod version. Update, then restart the game. |
| Something else broke | Press **F8** for the debug overlay (connection status and errors) and take a screenshot. |

**Bug reports:** post in the Workshop page's Bug Reports thread. Include the F8 screenshot and
`coop_log.txt` from `%APPDATA%\intravenous2` (every player's, if you can). After a crash, the log from
before the restart is `coop_log_prev.txt`.
For things that look different on two screens (an enemy, door or dropped gun in another spot), also send
`coop_sync_states_p<n>.txt` from the same folder, from the host and the joiner. It records the last 3
multiplayer sessions, several times a second.

## Credits

Mod by **TotallyTheTim**. Built with Claude Code (Anthropic's Claude) as an AI pair programmer.
Intravenous 2 is by Ivan Kotomin / Hyperstrange. This mod contains no game files.
