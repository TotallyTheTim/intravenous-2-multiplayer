# Builds dist/IV2-Coop-<version>.zip: the mod folder exactly as it installs into <Intravenous 2>/mods/coop,
# with the release flags (DEBUG off: no test bridge, no debug keys/overlay, no localhost menu).
import pathlib, re, shutil, subprocess, sys

root = pathlib.Path(__file__).parent
sys.path.insert(0, str(root.parent)); import strip; strip.sync()  # files/ is generated from src/ (one source for IV2 + IV3)
if subprocess.run([sys.executable, "check.py"], cwd=root, capture_output=True).returncode != 0:
    sys.exit("syntax check failed: run python check.py")

main = (root / "files" / "main.lua").read_text(encoding="utf-8")
version = re.search(r'VERSION = "([^"]+)"', main).group(1)
release_main, n = re.subn(r"^\tDEBUG = true,", "\tDEBUG = false,", main, flags=re.M)
if n != 1:
    sys.exit("could not switch DEBUG off in files/main.lua")
# The desync log stays on while playtests need it (Tim, 2026-10-26: a PVP "ghost kill" only one side had logged).
# --no-netlog switches it off: it rebuilds every NPC/door/item line 7.5 times a second (21 MB in one evening).
if "--no-netlog" in sys.argv:
    release_main = re.sub(r"^\tNET_LOG = true,", "\tNET_LOG = false,", release_main, flags=re.M)

dist = root / "dist"
if dist.exists():
    shutil.rmtree(dist)  # build output only
out = dist / "coop"
shutil.copytree(root / "files", out / "files", ignore=shutil.ignore_patterns("agent"))
(out / "files" / "main.lua").write_text(release_main, encoding="utf-8")
shutil.copy(root / "metadata", out / "metadata")
(out / "README.md").write_text((root / "README.md").read_text(encoding="utf-8").replace("{{VERSION}}", version), encoding="utf-8")

zip_path = shutil.make_archive(str(dist / f"IV2-Coop-{version}"), "zip", dist, "coop")
print(zip_path)
