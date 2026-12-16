# Wounds (first version, never run in the game)

Files that ship: `wounds.lua` (game hooks), `wound_core.lua` (placement, cutting, pieces), `wound_gfx.lua` (drawing).
All three go beside `renderer.lua` in `um_player3d\files`; add them to whatever list the installer copies.

## Hooking in

    python -B apply_hooks.py --check <renderer.lua>        # every anchor found exactly once?
    python -B apply_hooks.py <um_player3d files folder>    # edits renderer.lua there and copies the three modules

Run it on the renderer that is going to be installed (after the knockback work is merged). `--check` passes today on
`mod\um_player3d\files\renderer.lua` and `swarm\knock\renderer.lua`. It edits in place: keep a copy.
The edits are all in `apply()` in that script (15 small ones): load the module, keep the mesh file names in
`loadModel`, two calls in `draw3d` (geometry, after shading), `drawBody`, `drawGoon` (watch, update, pieces),
`releaseGoon`, and one line that stops the old bullets-over-bodies code pushing a corpse a second time.
Pushes use `U.impulse` / `U.momentum` when they exist, else a small one of my own.

## Where the numbers come from

From the game: bullet line, stop at walls, damage with range falloff, ammo calibre, aim target, `goon.headshot`
(crit), `playerActor.aiming`, explosion type and centre, `lastDamageType`, blood splatter and gibs.

Chosen by me: heights (head / heart / nipple plus deviation), hole sizes per calibre, which pellet count makes a
crater or takes a limb and within what range, what a mine or grenade takes by distance, piece flight.
Holes on a standing body keep the bullet's sideways position; the height is not something the game has.

## Checks

    python -B run.py tests     # placement, sizes, cuts on all 16 outfit meshes, bursts into dying and dead bodies
    python -B run.py smoke     # the game hooks and draw calls against stand-ins
    python -B run.py preview && python -B compose.py

## Second version: cuts anywhere, halves, broken bones

Upgrading a renderer that already has the hooks: copy the three modules over the old ones. No renderer change
(`apply_hooks.py <files folder>` does exactly that when it finds the hooks in place).

- Limbs come off at the point that was hit, a shoulder goes with its arm, and a close blast or point-blank buckshot can
  split the body at the waist or chest. The upper half is a small ragdoll of its own.
- Broken limbs use spare bone numbers above the skeleton's (the renderer's shader has 23; outfits use 19): at most 4.
- All of it only on dead bodies.

## Third version: damage adds up instead of dice

No renderer, ragdoll or knock change: copy the three modules.

- Each cross-section (torso slices, neck, places along the limbs) has tissue (a grid of cells) and bone. Every bullet
  or pellet takes away what its channel passes through (`C.round`, table `WOUND` and `SHOT`; `C.wound`). `C.judge`
  tears or breaks a section once too little is left (`C.TEAR`): a row of rifle rounds across the chest splits the body,
  thirty rounds into one spot only bore through. Grenades and mines feed the same model (`C.blastWounds`).
- A part that gives way comes straight off with the hit's momentum. Joining it by slack strings (`C.strands`) is kept
  behind `C.STRANDS` in `wound_core.lua`, off by default until it looks right. Broken bones still fold at the break.
- Torn edges are ragged. A hit no longer builds a patch mesh; meshes are rebuilt only when something comes off.
- Severed parts and upper halves take further hits (`C.strikePiece`).
- For balance / dying code: `rag.um3dLame` (also `W.lame(goon)`, core `C.lame(M, D)`) names the ragdoll points that
  cannot bear weight, plus `legL legR armL armR head split`.

    python -B tear_gif.py rifle|arm|neck [seed outfit pellets]   # previews\tear_*.gif (game pixels and close up)

The tear GIF scenes were made with the strings on.
`WOUND_RAGDOLL=<path>` runs the checks against another `ragdoll.lua` than the one in `mod\`.
