# Builds the public release (package.py, without the modded-gun icons) and writes dist/workshop_item.vdf for SteamCMD's
# workshop_build_item. Dry run by default; `python workshop.py --upload "change note"` actually uploads;
# --description also resends workshop/workshop_description.txt to an existing item.
# Settings come from dualwield/.env (gitignored; copy .env.example). STEAM_USER and STEAMCMD fall back to the co-op
# mod's ../coop/.env, so they live in one place. No password: run `steamcmd +login <user> +quit` once to cache it.
#   WORKSHOP_ITEM_ID=          (empty = create a new item; then paste the id SteamCMD prints into dualwield/.env)
#   WORKSHOP_VISIBILITY=2      (0 public, 1 friends, 2 private, 3 unlisted)
#   WORKSHOP_PREVIEW=          (.png/.jpg under 1 MB, relative to dualwield/; default workshop/preview_512.png)
# SteamCMD logs your Steam client out ("Session Replaced"): don't upload while you're playing, restart Steam after.
# Extra images/GIFs (workshop/gifs/) and tags can't be set through SteamCMD: add them on the Workshop page.
import json, os, pathlib, shutil, subprocess, sys

APPID = "2608270"
root = pathlib.Path(__file__).parent


def read_env(path):
    env = {}
    if path.is_file():
        for line in path.read_text(encoding="utf-8").splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip()
    return env


shared = read_env(root.parent / "coop" / ".env")
env = {k: shared[k] for k in ("STEAM_USER", "STEAMCMD") if shared.get(k)}
env.update({k: v for k, v in read_env(root / ".env").items() if v})
KEYS = ("STEAM_USER", "STEAMCMD", "WORKSHOP_ITEM_ID", "WORKSHOP_VISIBILITY", "WORKSHOP_PREVIEW")
env.update({k: os.environ[k] for k in KEYS if k in os.environ})  # one-off overrides
env.setdefault("WORKSHOP_PREVIEW", "workshop/preview_512.png")

for key in ("STEAM_USER", "STEAMCMD"):
    if not env.get(key):
        sys.exit(f"{key} is empty: set it in dualwield/.env or coop/.env (see .env.example)")
preview = (root / env["WORKSHOP_PREVIEW"]).resolve()
if preview.suffix.lower() not in (".png", ".jpg") or not preview.is_file():
    sys.exit(f"preview must be an existing .png/.jpg: {preview}")
if preview.stat().st_size >= 1024 * 1024:
    sys.exit(f"preview must be under 1 MB: {preview}")

subprocess.run([sys.executable, "package.py"], cwd=root, check=True)
# A Workshop item loads from <item>/main.lua (steam.LoadMod): its root is the files/ folder's contents plus
# metadata, not the mods/<name>/files layout of a local mod.
local_build = root / "dist" / "dualwield"
content = (root / "dist" / "workshop").resolve()
shutil.rmtree(content, ignore_errors=True)
shutil.copytree(local_build / "files", content)
shutil.copy2(local_build / "metadata", content / "metadata")
if any(content.rglob("dualwield_icons_modded.*")):
    sys.exit("modded-gun icons (other authors' art) are in the upload folder: refusing")
meta = json.loads((root / "metadata").read_text(encoding="utf-8"))
upload = "--upload" in sys.argv
resend_desc = "--description" in sys.argv  # also overwrite the page's description on an update
note = next((a for a in sys.argv[1:] if not a.startswith("--")), "")
note = note.replace('"', "'")  # the VDF writer doesn't escape quotes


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
# Description only on the first upload (or with --description), so edits made on the Workshop page aren't overwritten.
if fields["publishedfileid"] == "0" or resend_desc:
    desc = root / "workshop" / "workshop_description.txt"
    fields["description"] = desc.read_text(encoding="utf-8") if desc.is_file() else meta["description"]
vdf = root / "dist" / "workshop_item.vdf"
vdf.write_text('"workshopitem"\n{\n' + "".join(f"\t{q(k)} {q(v)}\n" for k, v in fields.items()) + "}\n", encoding="utf-8")
print(vdf.read_text(encoding="utf-8"))

if not upload:
    sys.exit("dry run: add --upload to send it")
subprocess.run([env["STEAMCMD"], "+login", env["STEAM_USER"], "+workshop_build_item", str(vdf), "+quit"], check=True)
if fields["publishedfileid"] == "0":
    print("First upload: put the PublishFileID printed above into WORKSHOP_ITEM_ID in dualwield/.env,")
    print("then add the GIFs from workshop/gifs/ and the tags on the Workshop page.")
