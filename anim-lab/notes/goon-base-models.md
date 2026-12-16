---
name: goon-base-models
description: "Choosing the IV3 goon's 3D base model; use downloads as shaped, keep swapping until the user says it looks right"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 6148c3d0-c14e-40fc-80ca-df74b241de06
  modified: 2026-12-12T14:27:59.200Z
---

For the goon model: put clothes and skin on a downloaded base as it is shaped. Do not exaggerate muscles or change its proportions. Keep swapping bases until the user says one looks right (outcome 2026-12-12: after comparing four bases side by side, the user picked male3 with the sprite proportions, head lowered).

**Why:** the user found the exaggerated build "comedic" and said "Put everything on the anaytime study as is".

**How to apply:** matching the sprites' proportions is a suggestion to offer, not something to do unasked. Compare bases side by side with the game's death poses, offline (the user prefers forced poses over game runs). Related: [[iv3-mod-base]]

**Later on 2026-12-12:** the user then disliked the male3 look too and asked to "start from a simpler body and then add slowly to increase score over many passes", with several scores and occasional pose fixes (built in anim-lab/fit/). The user also pointed out that the goon's shirt is open and its sides roll outward when on his back.

**Then:** male3 is NOT the starting point. Start from the simple tube body, fused into one connected mesh (no loose arms), score per pixel against the sprites, and apply what was learned one step at a time, keeping only what gains (`anim-lab/fit/`: simple_base.py, refine.py, export.py).
