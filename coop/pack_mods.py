# Friend zip: dist/IV2-mods-coop-<ver>-zombies-<ver>.zip
# Layout is a mods folder to extract into the Intravenous 2 game directory.
# Co-op ships with DEBUG off (no test bridge). Does not touch the working copies.
import pathlib, re, shutil

root = pathlib.Path(__file__).resolve().parents[1]  # repo root: coop/ and pvp/
import sys; sys.path.insert(0, str(root)); import strip; strip.sync()  # files/ is generated from src/ (one source for IV2 + IV3)
coop = root / "coop"
zombies = root.parent / "zombies"
main = (coop / "files" / "main.lua").read_text(encoding="utf-8")
ver = re.search(r'VERSION = "([^"]+)"', main).group(1)
release, n = re.subn(r"^\tDEBUG = true,", "\tDEBUG = false,", main, flags=re.M)
if n != 1:
    raise SystemExit("could not switch DEBUG off")
zmain = (zombies / "files" / "main.lua").read_text(encoding="utf-8")
zver = re.search(r'VERSION = "([^"]+)"', zmain).group(1)
map_file = zombies / "files" / "maps" / "ZMB_NUKETOWN_3.gdsmap"
if not map_file.is_file():
    raise SystemExit("Nuketown map missing from the zombies mod")

dist = coop / "dist"
dist.mkdir(exist_ok=True)
stage = dist / "_mods_stage"
if stage.exists():
    shutil.rmtree(stage)
mods = stage / "mods"
shutil.copytree(coop / "files", mods / "coop" / "files", ignore=shutil.ignore_patterns("agent"))
(mods / "coop" / "files" / "main.lua").write_text(release, encoding="utf-8")
shutil.copy(coop / "metadata", mods / "coop" / "metadata")
(mods / "coop" / "README.md").write_text(
    (coop / "README.md").read_text(encoding="utf-8").replace("{{VERSION}}", ver),
    encoding="utf-8",
)
shutil.copytree(zombies / "files", mods / "zombies" / "files")
shutil.copy(zombies / "metadata", mods / "zombies" / "metadata")
(stage / "README.txt").write_text(
    "Intravenous 2 mods: co-op %s and zombies %s (includes Nuketown).\n\n"
    "Extract this zip into the game folder:\n"
    "Steam -> Library -> Intravenous 2 -> right-click -> Manage -> Browse local files.\n\n"
    "You should end up with:\n"
    "  Intravenous 2\\mods\\coop\n"
    "  Intravenous 2\\mods\\zombies\n\n"
    "Every player needs this same zip. Start the game after extracting.\n"
    "Co-op is the Multiplayer button on the main menu. Zombies adds the Nuketown level.\n"
    % (ver, zver),
    encoding="utf-8",
)
zip_base = dist / ("IV2-mods-coop-%s-zombies-%s" % (ver, zver))
zip_file = zip_base.with_suffix(".zip")
if zip_file.exists():
    zip_file.unlink()
print(shutil.make_archive(str(zip_base), "zip", stage))
shutil.rmtree(stage)

# Zombies alone. Extract this zip into the game's mods folder.
zstage = dist / "_zombies_stage"
if zstage.exists():
    shutil.rmtree(zstage)
shutil.copytree(zombies / "files", zstage / "zombies" / "files")
shutil.copy(zombies / "metadata", zstage / "zombies" / "metadata")
zbase = dist / ("IV2-Zombies-%s" % zver)
zfile = zbase.with_suffix(".zip")
if zfile.exists():
    zfile.unlink()
print(shutil.make_archive(str(zbase), "zip", zstage))
shutil.rmtree(zstage)

# Co-op + PVP. Same layout as the friend zip: extract into the game directory.
pvp = root / "pvp"
pver = re.search(r'^local VERSION = "([^"]+)"', (pvp / "files" / "main.lua").read_text(encoding="utf-8"), re.M).group(1)
pstage = dist / "_pvp_stage"
if pstage.exists():
    shutil.rmtree(pstage)
pmods = pstage / "mods"
shutil.copytree(coop / "files", pmods / "coop" / "files", ignore=shutil.ignore_patterns("agent"))
(pmods / "coop" / "files" / "main.lua").write_text(release, encoding="utf-8")
shutil.copy(coop / "metadata", pmods / "coop" / "metadata")
(pmods / "coop" / "README.md").write_text(
    (coop / "README.md").read_text(encoding="utf-8").replace("{{VERSION}}", ver),
    encoding="utf-8",
)
shutil.copytree(pvp / "files", pmods / "pvp" / "files")
shutil.copy(pvp / "metadata", pmods / "pvp" / "metadata")
(pstage / "README.txt").write_text(
    "Intravenous 2 mods: co-op %s and PVP %s.\n\n"
    "Extract this zip into the game folder:\n"
    "Steam -> Library -> Intravenous 2 -> right-click -> Manage -> Browse local files.\n\n"
    "You should end up with:\n"
    "  Intravenous 2\\mods\\coop\n"
    "  Intravenous 2\\mods\\pvp\n\n"
    "Every player needs this same zip. Start the game after extracting.\n"
    "Co-op is the Multiplayer button on the main menu, PVP the PVP button (host picks the mode in PVP options).\n"
    % (ver, pver),
    encoding="utf-8",
)
pbase = dist / ("IV2-mods-coop-%s-pvp-%s" % (ver, pver))
if pbase.with_suffix(".zip").exists():
    pbase.with_suffix(".zip").unlink()
print(shutil.make_archive(str(pbase), "zip", pstage))
shutil.rmtree(pstage)
