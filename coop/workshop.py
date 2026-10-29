# Builds the release (package.py) and writes dist/workshop_item.vdf for SteamCMD's workshop_build_item.
# Dry run by default; `python workshop.py --upload "change note"` actually uploads.
# Reads .env (gitignored, no password: run `steamcmd +login <user> +quit` once to cache login + Steam Guard):
#   STEAM_USER=
#   STEAMCMD=C:\steamcmd\steamcmd.exe
#   WORKSHOP_ITEM_ID=          (empty = create new item; then paste the id SteamCMD writes into the vdf)
#   WORKSHOP_VISIBILITY=2      (0 public, 1 friends, 2 private, 3 unlisted)
#   WORKSHOP_PREVIEW=          (.png/.jpg under 1 MB)
import json, os, pathlib, shutil, subprocess, sys

APPID = "2608270"
root = pathlib.Path(__file__).parent
env = {}
for line in (root / ".env").read_text(encoding="utf-8").splitlines():
    if "=" in line and not line.lstrip().startswith("#"):
        k, v = line.split("=", 1)
        env[k.strip()] = v.strip()
KEYS = ("STEAM_USER", "STEAMCMD", "WORKSHOP_ITEM_ID", "WORKSHOP_VISIBILITY", "WORKSHOP_PREVIEW")
env.update({k: os.environ[k] for k in KEYS if k in os.environ})  # one-off overrides, e.g. WORKSHOP_VISIBILITY=2

for key in ("STEAM_USER", "STEAMCMD", "WORKSHOP_PREVIEW"):
    if not env.get(key):
        sys.exit(f"{key} is empty in .env")
preview = (root / env["WORKSHOP_PREVIEW"]).resolve()  # relative = from the repo root; absolute paths pass through
if preview.suffix.lower() not in (".png", ".jpg") or not preview.is_file():
    sys.exit(f"preview must be an existing .png/.jpg: {preview}")

subprocess.run([sys.executable, "package.py"], cwd=root, check=True)
# The game loads a Workshop item from <item>/main.lua (steam.LoadMod), unlike a local mod's
# mods/<name>/files/main.lua: the item root is the files/ folder's contents, plus metadata (the game's own
# uploader does the same). Uploading dist/coop as-is left main.lua one level down and the mod never loaded.
local_build = root / "dist" / "coop"
content = (root / "dist" / "workshop").resolve()
shutil.rmtree(content, ignore_errors=True)
shutil.copytree(local_build / "files", content)
for extra in ("metadata", "README.md"):
    shutil.copy2(local_build / extra, content / extra)
meta = json.loads((root / "metadata").read_text(encoding="utf-8"))
upload = "--upload" in sys.argv
describe = "--describe" in sys.argv  # push workshop_description.txt only: no new content, no change note
note = next((a for a in sys.argv[1:] if not a.startswith("--")), "")
# The VDF writer doesn't escape: a double quote in the note broke SteamCMD's parse (failed upload, 2026-10-07).
note = note.replace('"', "'")

def q(s):
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"') + '"'

fields = {
    "appid": APPID,
    "publishedfileid": env.get("WORKSHOP_ITEM_ID") or "0",
    "contentfolder": content,
    "previewfile": preview,
    "visibility": env.get("WORKSHOP_VISIBILITY", "2"),
    "title": meta["title"],
    "changenote": note,
}
# Description only on the first upload (or --describe) so edits made on the Workshop page aren't overwritten.
if describe:
    for k in ("contentfolder", "previewfile", "changenote"):
        del fields[k]
    fields["description"] = (root / "workshop_description.txt").read_text(encoding="utf-8").replace('"', "'")
elif fields["publishedfileid"] == "0":
    fields["description"] = meta["description"]
vdf = root / "dist" / "workshop_item.vdf"
vdf.write_text('"workshopitem"\n{\n' + "".join(f"\t{q(k)} {q(v)}\n" for k, v in fields.items()) + "}\n", encoding="utf-8")
print(vdf.read_text(encoding="utf-8"))

if not upload:
    sys.exit("dry run: add --upload to send it")
subprocess.run([env["STEAMCMD"], "+login", env["STEAM_USER"], "+workshop_build_item", str(vdf), "+quit"], check=True)
if fields["publishedfileid"] == "0":
    print("First upload: put the PublishFileID printed above into WORKSHOP_ITEM_ID in .env")
