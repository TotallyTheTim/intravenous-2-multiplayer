#!/usr/bin/env bash
# Linux installer (Steam + Proton, Steam Deck included): links the mods into <Intravenous 2>/mods/<mod>.
# Nothing in the game itself is changed; the mods folder is the official local-mods location.
#
#   ./install.sh                    co-op + PVP, symlinked to this checkout
#   ./install.sh coop               only the named mods (coop pvp dualwield patrol_squads)
#   ./install.sh --all              all four
#   ./install.sh --release          co-op with DEBUG off, as in the released zip (for playing, not testing)
#   ./install.sh --copy             real copies instead of symlinks (Flatpak Steam, checkout outside $HOME)
#   ./install.sh --zip FILE.zip     unpack a built release zip (IV2-Coop-<ver>.zip, IV2-PVP-<ver>.zip) instead
#   ./install.sh --remove [mod...]  take them out again
#   ./install.sh --game DIR         game folder, if it is not found (or set IV2_DIR)
#
# The folders in mods/ are real and every file in them is a symlink: Wine shows a symlinked *folder* to the game as
# a reparse point, which a Windows program may refuse to walk, while a symlinked file looks like a plain file.
# After a git pull or an edit in src/, run this again: it regenerates files/ and links files that are new.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
GAME_NAME="Intravenous 2"
ALL_MODS=(coop pvp dualwield patrol_squads)
GENERATED=(coop pvp) # files/ comes from src/ through strip.py; the others have files/ in git

mode=link release=0 remove=0 game="${IV2_DIR:-}" mods=() zips=()
die() { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }

while (($#)); do
	case "$1" in
		--copy) mode=copy ;;
		--release) release=1 ;;
		--remove) remove=1 ;;
		--all) mods=("${ALL_MODS[@]}") ;;
		--game) (($# > 1)) || die "--game needs a folder"; game="$2"; shift ;;
		--zip) (($# > 1)) || die "--zip needs a file"; zips+=("$2"); shift ;;
		--zip=*) zips+=("${1#--zip=}") ;;
		--game=*) game="${1#--game=}" ;;
		-h | --help) sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
		-*) die "unknown option $1 (see --help)" ;;
		*)
			[[ " ${ALL_MODS[*]} " == *" $1 "* ]] || die "unknown mod '$1' (known: ${ALL_MODS[*]})"
			mods+=("$1")
			;;
	esac
	shift
done
((${#mods[@]})) || mods=(coop pvp)
for z in ${zips[@]+"${zips[@]}"}; do [[ -f "$z" ]] || die "no such zip: $z"; done

# --- find the game: every Steam root, then every library its libraryfolders.vdf names ---
find_game() {
	local root lib vdf libs=()
	for root in "${XDG_DATA_HOME:-$HOME/.local/share}/Steam" "$HOME/.steam/steam" "$HOME/.steam/root" \
		"$HOME/.steam/debian-installation" "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam" \
		"$HOME/.var/app/com.valvesoftware.Steam/data/Steam" "$HOME/snap/steam/common/.local/share/Steam"; do
		[[ -d "$root/steamapps" ]] || continue
		libs+=("$root")
		for vdf in "$root/steamapps/libraryfolders.vdf" "$root/config/libraryfolders.vdf"; do
			[[ -f "$vdf" ]] || continue
			while IFS= read -r lib; do
				[[ -n "$lib" ]] && libs+=("$lib")
			done < <(sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$vdf")
		done
	done
	for lib in ${libs[@]+"${libs[@]}"}; do
		if [[ -d "$lib/steamapps/common/$GAME_NAME" ]]; then
			(cd "$lib/steamapps/common/$GAME_NAME" && pwd -P)
			return 0
		fi
	done
	return 1
}

if [[ -n "$game" ]]; then
	[[ -d "$game" ]] || die "no such folder: $game"
	game="$(cd "$game" && pwd -P)"
else
	game="$(find_game)" || die "could not find '$GAME_NAME' in a Steam library.
Install it in Steam first, or pass the folder: ./install.sh --game '/path/to/steamapps/common/$GAME_NAME'
(Steam: right-click the game, Manage, Browse local files)"
fi
compgen -G "$game/*.exe" >/dev/null || warn "no .exe in $game: is this really the game folder?"

# The game runs under Wine, which ignores case: reuse an existing Mods/MODS folder instead of adding a second one.
mods_dir="$(find "$game" -mindepth 1 -maxdepth 1 -type d -iname mods -print -quit)"
mods_dir="${mods_dir:-$game/mods}"

if ((remove)); then
	for mod in "${mods[@]}"; do
		if [[ -e "$mods_dir/$mod" || -L "$mods_dir/$mod" ]]; then
			rm -rf -- "${mods_dir:?}/$mod"
			echo "removed $mods_dir/$mod"
		else
			echo "not installed: $mods_dir/$mod"
		fi
	done
	exit 0
fi

# --- a release zip holds <mod>/files + <mod>/metadata: replace that mod folder with the zip's contents ---
if ((${#zips[@]})); then
	PY="$(command -v python3 || command -v python || true)"
	[[ -n "$PY" ]] || die "python3 is needed to unpack the zip"
	mkdir -p "$mods_dir"
	for z in "${zips[@]}"; do
		"$PY" - "$z" "$mods_dir" <<-'EOF'
			import pathlib, shutil, sys, zipfile
			zf, mods = zipfile.ZipFile(sys.argv[1]), pathlib.Path(sys.argv[2])
			names = [n for n in zf.namelist() if not n.endswith("/")]
			tops = sorted({n.split("/")[0] for n in names})
			for top in tops:
			    if f"{top}/files/main.lua" not in names or f"{top}/metadata" not in names:
			        sys.exit(f"error: {sys.argv[1]} is not a mod zip (no {top}/files/main.lua + {top}/metadata)")
			for top in tops:
			    old = mods / top
			    if old.is_symlink():
			        old.unlink()
			    elif old.exists():
			        shutil.rmtree(old)
			zf.extractall(mods)
			for top in tops:
			    print(f"installed {top} from {pathlib.Path(sys.argv[1]).name} -> {mods / top}")
		EOF
	done
	echo "Start the game from Steam: the main menu should now have a Multiplayer button."
	exit 0
fi

# --- symlinks only work if the game can see this checkout from inside its sandbox ---
if [[ $mode == link ]]; then
	if [[ "$game" == "$HOME/.var/app/"* || "$game" == "$HOME/snap/"* ]]; then
		warn "Steam is sandboxed here (Flatpak/Snap) and may not see $REPO. If the mods do not show up, run again with --copy."
	elif [[ "$REPO" != "$HOME" && "$REPO" != "$HOME/"* ]]; then
		warn "$REPO is outside your home folder; the Steam Linux Runtime only shares \$HOME and the Steam libraries with the game. If the mods do not show up, run again with --copy."
	fi
fi

# --- generate files/ for the IV2 build (not strip.sync(): that also writes the IV3 folders next to this repo) ---
need_gen=0
for mod in "${mods[@]}"; do [[ " ${GENERATED[*]} " == *" $mod "* ]] && need_gen=1; done
if ((need_gen)); then
	PY="$(command -v python3 || command -v python || true)"
	[[ -n "$PY" ]] || die "python3 is needed to generate files/ from src/ (install python3 and run again)"
	for mod in "${mods[@]}"; do
		[[ " ${GENERATED[*]} " == *" $mod "* ]] || continue
		PYTHONDONTWRITEBYTECODE=1 "$PY" - "$REPO" "$mod" <<-'EOF'
			import sys
			sys.path.insert(0, sys.argv[1])
			import strip
			mod = sys.argv[2]
			strip.write(strip.render(mod, "iv2"), strip.TARGETS[mod]["iv2"])
		EOF
	done
fi

# --- optional syntax check (Windows uses the game's lua51.dll for this; here only if luajit is installed) ---
if command -v luajit >/dev/null; then
	for mod in "${mods[@]}"; do
		while IFS= read -r -d '' f; do
			luajit -bl "$f" >/dev/null || die "syntax error in $f (nothing was installed)"
		done < <(find "$REPO/$mod/files" -name '*.lua' -type f -print0)
	done
fi

place() { # place <source file> <destination>
	rm -f -- "$2"
	if [[ $mode == copy ]]; then cp -- "$1" "$2"; else ln -s -- "$1" "$2"; fi
}

for mod in "${mods[@]}"; do
	src="$REPO/$mod"
	dest="$mods_dir/$mod"
	[[ -f "$src/files/main.lua" && -f "$src/metadata" ]] || die "$src has no files/main.lua or metadata"

	# An older install that linked the whole folder: drop the link, never write through it into the checkout.
	if [[ -L "$dest" ]]; then rm -f -- "$dest"; fi
	if [[ -L "$dest/files" ]]; then rm -f -- "$dest/files"; fi
	mkdir -p "$dest/files"
	# Clear the old install, except files/agent/: the test harness keeps its command files there while the game runs.
	find "$dest/files" -mindepth 1 -maxdepth 1 ! -name agent -exec rm -rf -- {} +

	n=0
	while IFS= read -r -d '' f; do
		rel="${f#"$src/files/"}"
		[[ "$rel" == agent/* ]] && continue
		mkdir -p "$(dirname "$dest/files/$rel")"
		place "$f" "$dest/files/$rel"
		n=$((n + 1))
	done < <(find "$src/files" -type f -print0)
	place "$src/metadata" "$dest/metadata"

	note="$mode"
	if ((release)) && [[ $mod == coop ]]; then
		# Same switch as coop/package.py; main.lua becomes a real file because it differs from the checkout.
		grep -q $'^\tDEBUG = true,' "$src/files/main.lua" || die "could not switch DEBUG off in coop/files/main.lua"
		rm -f -- "$dest/files/main.lua"
		sed $'s/^\tDEBUG = true,/\tDEBUG = false,/' "$src/files/main.lua" >"$dest/files/main.lua"
		note="$mode, release: DEBUG off"
	fi
	echo "installed $mod ($n files, $note) -> $dest"
done

# Where the logs for bug reports end up (the Windows %APPDATA%\intravenous2, inside the game's Proton prefix).
steamapps="$(dirname "$(dirname "$game")")"
manifest="$(grep -l "\"installdir\"[[:space:]]*\"$(basename "$game")\"" "$steamapps"/appmanifest_*.acf 2>/dev/null | head -n 1 || true)"
if [[ -n "$manifest" ]]; then
	appid="$(basename "$manifest" .acf)"
	appid="${appid#appmanifest_}"
	echo "logs: $steamapps/compatdata/$appid/pfx/drive_c/users/steamuser/AppData/Roaming/intravenous2/coop_log.txt"
fi
echo "Start the game from Steam: the main menu should now have a Multiplayer button."
