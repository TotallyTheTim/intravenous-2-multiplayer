"""Builds coop/dist/IV2-Coop-<ver>-linux.sh: one file to send to a Linux player (Steam + Proton, Steam Deck).
It carries the release build of co-op and PVP (DEBUG off, as package.py ships them) and installs them into
<Intravenous 2>/mods. The player runs:  bash IV2-Coop-<ver>-linux.sh      (--remove takes the mods out again)

    python tools/make_linux_installer.py
"""
import base64, io, pathlib, re, sys, tarfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT))
import strip

files = {}
for mod in ("coop", "pvp"):
    for rel, data in strip.render(mod, "iv2").items():
        if rel.split("/")[0] != "agent":
            files[f"{mod}/files/{rel}"] = data
    files[f"{mod}/metadata"] = (ROOT / mod / "metadata").read_bytes()

main = files["coop/files/main.lua"].decode("utf-8")
version = re.search(r'VERSION = "([^"]+)"', main).group(1)
pvp_version = re.search(r'^local VERSION = "([^"]+)"', files["pvp/files/main.lua"].decode("utf-8"), re.M).group(1)
main, n = re.subn(r"^\tDEBUG = true,", "\tDEBUG = false,", main, flags=re.M)
if n != 1:
    sys.exit("could not switch DEBUG off in coop main.lua")
files["coop/files/main.lua"] = main.encode("utf-8")
files["coop/README.md"] = (ROOT / "coop" / "README.md").read_text(encoding="utf-8").replace("{{VERSION}}", version).encode("utf-8")

buf = io.BytesIO()
with tarfile.open(fileobj=buf, mode="w:gz") as tar:
    for name in sorted(files):
        info = tarfile.TarInfo(name)
        info.size, info.mode = len(files[name]), 0o644
        tar.addfile(info, io.BytesIO(files[name]))
payload = base64.encodebytes(buf.getvalue()).decode("ascii")

SCRIPT = r'''#!/usr/bin/env bash
# Intravenous 2 - Online Co-op @COOP@ + PVP @PVP@: installer for Linux (Steam + Proton, Steam Deck).
#   bash @NAME@                install into <Intravenous 2>/mods (replaces an older install)
#   bash @NAME@ --remove       take the mods out again
#   bash @NAME@ --game DIR     if the game folder is not found
# Nothing in the game itself is changed. Everyone in a session needs the same mod version.
set -euo pipefail
GAME_NAME="Intravenous 2"
MODS=(coop pvp)
remove=0 game="${IV2_DIR:-}"
die() { echo "error: $*" >&2; exit 1; }
while (($#)); do
	case "$1" in
		--remove) remove=1 ;;
		--game) (($# > 1)) || die "--game needs a folder"; game="$2"; shift ;;
		--game=*) game="${1#--game=}" ;;
		-h | --help) sed -n '2,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown option $1 (see --help)" ;;
	esac
	shift
done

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
Install it in Steam first, or pass the folder: bash $(basename "${BASH_SOURCE[0]}") --game '/path/to/steamapps/common/$GAME_NAME'
(Steam: right-click the game, Manage, Browse local files)"
fi

# The game runs under Wine, which ignores case: reuse an existing Mods/MODS folder.
mods_dir="$(find "$game" -mindepth 1 -maxdepth 1 -type d -iname mods -print -quit)"
mods_dir="${mods_dir:-$game/mods}"

if ((remove)); then
	for mod in "${MODS[@]}"; do
		if [[ -e "$mods_dir/$mod" || -L "$mods_dir/$mod" ]]; then
			rm -rf -- "${mods_dir:?}/$mod"
			echo "removed $mods_dir/$mod"
		fi
	done
	exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
sed '1,/^__PAYLOAD__$/d' "${BASH_SOURCE[0]}" | base64 -d | tar -xzf - -C "$tmp" || die "this file is damaged: download it again"
for mod in "${MODS[@]}"; do
	[[ -f "$tmp/$mod/files/main.lua" && -f "$tmp/$mod/metadata" ]] || die "this file is damaged: download it again"
done
mkdir -p "$mods_dir"
for mod in "${MODS[@]}"; do
	rm -rf -- "${mods_dir:?}/$mod"
	cp -r -- "$tmp/$mod" "$mods_dir/$mod"
	echo "installed $mod -> $mods_dir/$mod"
done
echo "Done (co-op @COOP@, PVP @PVP@). Start Intravenous 2 from Steam: the main menu now has a Multiplayer button."
exit 0
__PAYLOAD__
'''
name = f"IV2-Coop-{version}-linux.sh"
out = ROOT / "coop" / "dist" / name
out.parent.mkdir(parents=True, exist_ok=True)
text = SCRIPT.replace("@COOP@", version).replace("@PVP@", pvp_version).replace("@NAME@", name) + payload
out.write_bytes(text.encode("utf-8"))  # LF line endings on every OS
print(out)
