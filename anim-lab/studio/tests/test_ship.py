"""ship.py's rules, without building outfits or touching the game. Run by ship.py, or: python -B studio/tests/test_ship.py"""
import json, pathlib, sys, tempfile

sys.dont_write_bytecode = True
STUDIO = pathlib.Path(__file__).resolve().parent.parent
sys.path[:0] = [str(STUDIO), str(STUDIO / "lib")]
import ship, garment, scene

def stops(fn, *a):
    try: fn(*a)
    except ship.Stop: return True
    return False

HOOD = dict(name="h", replaces="hood_collar", gear={"id": 0}, wearers=["gideon", "merc", "bandit4"], params={"a": {"value": 1.0}})

def test_expected_gear_only_loses_what_was_replaced():
    text = ship.expected_tests((ship.CLOTH / "tests.lua").read_text(encoding="utf-8"), {"h": HOOD})
    assert "merc = {CARRIER, CAP}," in text and "gideon = {CARRIER}," in text and "bandit4 = {FRONT}," in text
    smoke = (ship.CLOTH / "smoke.lua").read_text(encoding="utf-8")
    assert '== "1,2"' in ship.expected_smoke(smoke, {"h": HOOD}), "merc keeps carrier and cap"
    assert ship.expected_smoke(smoke, {}) == smoke

def test_hinge():
    text = (ship.CLOTH / "cloth.lua").read_text(encoding="utf-8")
    assert ship.cloth_lua(text, {"h": HOOD}, {"h": 0}) == text, "a fixed hood changes nothing"
    loose = dict(HOOD, gear={"id": 10})
    assert stops(ship.cloth_lua, text, {"h": loose}, {"h": 10}), "a hinge with no limit"
    assert stops(ship.cloth_lua, text, {"h": dict(loose, gear={"id": 10, "hinge": {"max": 1.3}})}, {"h": 10}), "over the head"
    low = ship.cloth_lua(text, {"h": dict(loose, gear={"id": 10, "hinge": {"max": 0.25}})}, {"h": 10})
    assert low != text and "max = 0.25" in low
    original = ship.HINGE_LINE.search(text).group(0)
    assert ship.cloth_lua(low, {}, {}, original) == text, "put back once no garment hinges"

def test_approval():
    keep = ship.APPROVED
    with tempfile.TemporaryDirectory() as d:
        ship.APPROVED = pathlib.Path(d)
        try:
            assert ship.unapproved({"h": HOOD})
            (ship.APPROVED / "h.json").write_text(json.dumps(dict(params={"a": 1.0}, wearers=HOOD["wearers"])))
            assert not ship.unapproved({"h": HOOD})
            assert ship.unapproved({"h": dict(HOOD, params={"a": {"value": 1.1}})})
            assert ship.unapproved({"h": dict(HOOD, wearers=["merc"])})
        finally: ship.APPROVED = keep

def test_preview_reads_stock_outfits_so_an_install_cannot_double_the_hood():
    stock = ship.CLOTH / "data" / "outfits"
    assert scene.MESHES.resolve() == stock.resolve(), f"scene.outfit reads {scene.MESHES}"
    assert all("swarm/cloth/data" not in rel for rel in ship.owned()) and ship.MOD.resolve() not in stock.resolve().parents
    for path in (STUDIO / "garments").glob("*.json"):
        spec = garment.load(path.stem)
        gear = garment.GEAR.get(spec.get("replaces"), 0)
        if not gear: continue
        for w in spec["wearers"]:
            assert (scene.Outfit(w).gear == gear).any(), f"{w}: the stock outfit no longer has {spec['replaces']}"

def test_backup_and_rollback_in_a_scratch_folder():
    """the same functions --rollback runs, pointed at made-up folders: nothing of the lab or the game is involved."""
    keep = ship.MOD, ship.WORK, ship.install, ship.game_running
    with tempfile.TemporaryDirectory() as d:
        d = pathlib.Path(d)
        ship.MOD, ship.WORK, game = d / "mod", d / "work", d / "game"

        def fake_install(src):
            for p in pathlib.Path(src).rglob("*"):
                if p.is_file(): ship.copy(p, game / p.relative_to(src))

        ship.install, ship.game_running = fake_install, lambda: False
        try:
            for rel in ship.owned() + ["files/other.lua"]:
                p = ship.MOD / rel; p.parent.mkdir(parents=True, exist_ok=True); p.write_text("old " + rel)
            fake_install(ship.MOD)
            before = ship.tree(game)
            ship.write_json(ship.WORK / "state.json", dict(garments=[]))
            ship.backup(game)
            for rel in ship.owned(): (ship.MOD / rel).write_text("new")
            (ship.MOD / "files" / "other.lua").write_text("someone else's later edit")
            fake_install(ship.MOD)
            ship.write_json(ship.WORK / "state.json", dict(garments=["h"]))
            ship.rollback(game)
            assert ship.tree(game) == before
            assert all((ship.MOD / rel).read_text() == "old " + rel for rel in ship.owned())
            assert (ship.MOD / "files" / "other.lua").read_text() == "someone else's later edit", "not ours to undo"
            assert ship.read_json(ship.WORK / "state.json", None) == dict(garments=[])
            assert stops(ship.rollback, game), "nothing left to roll back"
        finally: ship.MOD, ship.WORK, ship.install, ship.game_running = keep

if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"): fn(); print("PASS ", name)
