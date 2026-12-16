---
name: model-colouring-method
description: "How Tim wants the 3D models coloured, and what Steve should look like"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 6148c3d0-c14e-40fc-80ca-df74b241de06
  modified: 2026-12-12T16:41:25.448Z
---

Colour each surface (skin, then every cloth) by adjusting it over many iterations until its colours are as close as possible to the sprites' and it has about the same amount of dark and light pixels. Fix fit and shape first, colour afterwards (said 2026-12-12).

**Why:** one-shot palette fitting from misaligned pixels gave wrong tones (maroon skin, cream pouches).

**How to apply:** per material, score both colour distance and the share of each shade, iterate, and show results. Gear must sit tight on the body, including in walk poses.

Steve's design follows the game's artwork without gloves: balaclava over nose and mouth, bare arms, tank top, chest rig with pouches, crossed back straps, thigh holster, brown boots with a muted darker sole. No brown strap across the chest, no grey heel. See [[goon-base-models]].

More design choices: thigh strap drawn tight and in an unobtrusive dark colour (not brown); the cross on the back must stand out as clearly as in the game's sprites.
