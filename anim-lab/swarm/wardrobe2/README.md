# Fitting clothes to the game's sprites (offline)

Nothing here writes to `mod\` or the game. Inputs: the installed looks (`mod\...\outfits\outfits.lua`), the sprites
(`raw\`), the fitted death poses (`swarm\poses\fitted.json`). Run everything with `python -B` from this folder.

| file | what it does |
|---|---|
| `harness.py` | builds an outfit through the normal pipeline (flaps.py split, muscles, colour columns), draws every death pose and a top view, scores them |
| `items2.py` | new or replaced pieces, registered in the wardrobe's item table. Replaces `hood_collar` with the modelled hood |
| `fast.py` | builds the outfit once without a piece, then only rebuilds the piece: about 0.6 s a try |
| `hoodfit.py` | searches one piece's shape over all its wearers (`shape N`), then each wearer's shade limits (`colour`) |
| `materials.py` | per outfit and surface: colours, shade limits, pattern strength, rim |
| `close.py` | a smooth large view of the mesh, to judge the model itself |

## A new garment

1. Write it as an item in `items2.py` (`@L.item(name, layer)`). Give hinged cloth a gear number in `Q.GEAR`
   (10 = hood flap); knocked-off hats need gear 2, 3 or 4.
2. Shading that must read whatever way the light falls (hems, mouths, seams) goes in the pattern: register it in
   `detail.BY_SLOT` for its slot, as the hood does, and give that slot pattern strength 1.
3. Copy `hoodfit.py`: set the wearers, the start shape, the ranges, and the sprite's light colours (read them off the
   sprite pixels). The score adds "do the light pixels sit where the sprite has them" to the overall match, because the
   overall match alone prefers dull, flat colours.
4. Look at the result at pixel size and with `close.py`. Do not take the number's word for it.
5. Run `materials.py` for the wearers.

## The material score

Pixel match (colour-weighted, blood masked), minus the wrong mix of colours on each surface, minus the difference in
how often neighbouring pixels share a colour. Colours are only ever ones the sprites have on that surface (or the
installed ones). There is no extra shine control: a highlight is a top colour with a high shade limit.

## Installing (not done)

The new `hood` function goes into `fit\wardrobe_lib.py` as `hood_collar` (with the pattern in `swarm\colour\detail.py`),
the three wearers' `.bin`/`.idx` are rebuilt, and the materials go into `outfits.lua` (`ramps`, `cuts` = standing,
`cutsDown` = lying, `rim`; pattern strength is baked into the `.bin`). `cloth.lua` needs no change: the hood keeps
gear 10.
