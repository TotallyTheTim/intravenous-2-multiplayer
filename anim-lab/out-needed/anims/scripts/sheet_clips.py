"""All exported clips, 8 frames each, for looking over -> work/clips_<rig>.png"""
import json
from PIL import Image, ImageDraw
from common import *
from render import render_clip
import render, numpy as np
for rig in ("player", "goon"):
    files = sorted((ANIMS / "clips" / rig).glob("*.bin")); C = 72; Z = 2
    im = Image.new("RGBA", (8 * C * Z, len(files) * C * Z), (90, 92, 100, 255)); d = ImageDraw.Draw(im)
    for r, f in enumerate(files):
        n = f.stat().st_size // ((19 if rig == "player" else 21) * 64)
        for k, fr in enumerate(render_clip(rig, f, [round(i * (n - 1) / 7) for i in range(8)])):
            im.alpha_composite(Image.fromarray(fr).crop((64 - 36, 64 - 40, 64 + 36, 64 + 32)).resize((C * Z, C * Z), Image.NEAREST), (k * C * Z, r * C * Z))
        d.text((2, r * C * Z + 1), f.stem, fill=(255, 255, 0))
    if rig == "goon":
        im.crop((0, 0, im.width, im.height // 2)).save(ANIMS / "work" / "clips_goon_a.png"); im.crop((0, im.height // 2, im.width, im.height)).save(ANIMS / "work" / "clips_goon_b.png")
    else:
        im.crop((0, 0, im.width, im.height // 2)).save(ANIMS / "work" / "clips_player_a.png"); im.crop((0, im.height // 2, im.width, im.height)).save(ANIMS / "work" / "clips_player_b.png")
