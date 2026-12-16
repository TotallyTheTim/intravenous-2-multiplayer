"""Reading the game art kept in ref/ (extracted from the user's own game; git-ignored)."""
import re, pathlib
from PIL import Image
HERE = pathlib.Path(__file__).resolve().parent
REF = HERE / "ref"
LINE = re.compile(r"^(\S+) = (\d+) (\d+) (\d+) (\d+)\s*$")
_img = {}
def atlas(sheet):
    d = {}
    for line in (REF / f"textures__spritesheets__{sheet}.txt").read_text().splitlines():
        m = LINE.match(line)
        if m:
            for n in m.group(1).split("|"): d[n] = tuple(map(int, m.groups()[1:]))
    return d
def img(sheet):
    if sheet not in _img: _img[sheet] = Image.open(REF / f"textures__spritesheets__{sheet}.png").convert("RGBA")
    return _img[sheet]
def crop(sheet, rect): x, y, w, h = rect; return img(sheet).crop((x, y, x + w, y + h))
SHEETS = ["bs_actor_animations", "bs_actor_animations_iv3", "bs_actor_animations_iv2goons", "bs_actor_animations_iv3_prologue"]
