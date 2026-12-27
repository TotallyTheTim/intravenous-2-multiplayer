# IV3 3D-rendered animations mod: plan (draft)

## Idea
IV3's actors are flat 2D top-down sprite animations. Replace them with frames rendered from a simple 3D humanoid
(top-down camera, like the game), posed to match the original animations, then pushed back to pixel art by a
pixelation step so it fits the game's look.

## What recon found (IV3 v1.9.0, read from the exe archive, nothing modified)
- Actor art is in `textures/spritesheets/bs_actor_animations*.png` (+ `_iv2goons`, `_iv3`, `_iv3_prologue`).
- Each sheet has a plain-text atlas `.txt`: `name = x y w h`, frame names like `baldie_death_1 ... _9`. So every
  animation is already a numbered frame sequence we can enumerate. Characters are ~20-60 px per frame.
- Animation definitions are compiled Lua in `game/actors/animations/*.lua` (goon_<weapon>.lua, pedestrian, decor,
  iv3_prologue/*). Frame rates, loops and the engine's own rotation of the sprite need reading (phase 1).
- The loader base already runs mods in IV3 (see `IV3_MOD_INSTALLER_PLAN.md`).
- No Blender on this PC. Python 3.13 is there. fal is not needed (we build the model ourselves).
- Game art is extracted locally into `anim-lab/` only for analysis; it is git-ignored and never goes in a mod,
  repo or release.

## Phases (each ends in something you can look at)
**1. Animation catalogue and tests.** Extract the sheets, parse atlases into `catalog.json` (actor, animation,
frames, size, anchor), and give every animation a test: a named case with its frames, a contact sheet and a
looping preview. Test groups the way you listed them: walk slow / walk fast / sprint / prone / crawl / reload /
idle / aim / death / knockdown. Output: `anim-lab/tests/<group>/<actor>_<anim>.png` plus an index page.
**2. Reference measurements.** Per frame: silhouette mask, bounding box, centre of mass, facing, scale in pixels.
These are the numbers phase 4 must match.
**3. The 3D model.** A basic rigged humanoid (head, torso, shoulders, arms, legs, optional weapon), built
procedurally. Renderer: orthographic top-down, one heading per frame (the engine rotates sprites; to be confirmed).
Option A Blender (nicer lighting, needs a ~400 MB install), option B small Python/numpy rasteriser (no install,
enough for silhouettes and flat shading). Recommended: B first, Blender later if we want better looks.
**4. Silhouette match.** For every reference frame, fit the rig's joints so the rendered silhouette matches the
original (IoU score per frame, shown in the tests as pass/fail against a threshold, e.g. 0.8). Walk, sprint, prone
and crawl first; reload and weapon poses after.
**5. Paint.** Colour per side (top of head, shoulders, back, arms, legs) and a few details (vest, belt, hands),
compared to the original frames' colours; score colour error next to the silhouette score.
**6. Pixel shader.** Smooth 3D render to pixel art: downsample to the game's frame size, palette snap to the
game's colours, 1 px outline like the originals. Baked first; a runtime shader later if worth it.
**7. In-game.** Pack new spritesheets, hook them with a mod (the old loader registered actor spritesheets with
`render:registerActorSpritesheet`, to be confirmed for IV3), and run the same tests in the real game with the
`um_bridge.on` test bridge. Side-by-side screenshots original vs new.

## Tests (examples)
`walk_slow`, `walk_fast`, `sprint`, `prone_idle`, `crawl`, `reload_<weapon>`, `idle`, `aim_<weapon>`, `death`,
`knockdown`. Each has: frames found, fps and loop, silhouette IoU per frame, colour error, a looping preview.

## Risks
- Sprites are tiny (about 25-60 px): silhouettes are mostly head, shoulders, arms and weapon. Matching mainly means
  getting limb positions right.
- Frame rate and playback code is compiled Lua; reading it needs the same string-dump approach as before.
- Copyright: the original frames are the game's art. They are used only locally as measurement references.

## Decisions needed
1. Renderer: Python rasteriser first (recommended) or install Blender?
2. ~~First target~~ decided: Steve (user, 2026-12-11), the `player_*` frame set (teal helmet; `gideon_*` is the purple/red one). Confirm it is Steve in phase 7 from the game's code.

## Status (2026-12-11)
Phase 1 done for Steve (`player_*`): `anim-lab/extract.py` (sheets out of the exe), `catalog.py` (atlas -> catalog;
`a|b = rect` lines mean two frames share one picture), `tests.py` (named tests). 229 tests: walk 29, sprint 1 (`unarmed_run`),
crawl 4, prone/get_up 1, reload 40, shoot 20, idle 29, melee 36, death 4, interact/other 83. Open `anim-lab/out/index.html`.
Frames are about 20-50 px, drawn head-up; the engine rotates them. Not yet known: fps/loop per animation (compiled Lua),
how slow vs fast walk is chosen. Everything under `anim-lab/raw` and `anim-lab/out` is git-ignored game art.

## Update: calibrate proportions first (user, 2026-12-11)
Fitting one animation tightly overfits the body. New approach, in `anim-lab/`:
- `render3d.py` v2: oriented-ellipsoid renderer + full 3D rig (body yaw/pitch/roll, spine bend and twist, head, 3-joint
  arms and legs, simple weapon capsule). Body SHAPE (shoulder width, torso depth/length, limb lengths, head size) is shared
  by all frames; POSE is per frame.
- `calib.py`: 56 frames from 19 animations (idle, walk, run, crawl, get-up, 4 deaths, melee, kick, pistol/rifle/shotgun
  walk, shoot and reload). Alternates: fit every frame's pose (parallel, multi-start incl. lying prone/supine), then fit the
  shared shape on all frames at once. Output `out/calib_sheet.png` (reference | render | diff) and `out/calib.json`.
First prototype on 3 animations before this change: IoU idle 0.96, walk 0.91, sprint 0.86.

## How the game draws actors, and what that means for 3D (recon 2026-12-11, from strings in the exe's compiled Lua)
- All actor sheets are stitched into one atlas at startup (`game/spritebatches.lua`: `stitchedActorSpritesheet`,
  `render:registerActorSpritesheet`). Sprites are drawn from atlas quads and rotated by the actor's view angle at runtime
  (`getViewAngle`; frames are drawn head-up). So ONE heading per frame is enough.
- Every frame has an origin offset (`originOffset`, `frameConfigs`), animations are layered (torso / legs: `player_legs_walk`,
  `onLegsAnimFinished`) and carry frame-indexed events (`MAGOUT`, `MAGINSERTING`, `MAGIN`, `BOLTCLOSE`, footsteps).
  => Keep names, frame counts and rect sizes identical; replace only the pixels.
- Player animation code: `game/player/animations/*.lua` (prone.lua, mk23.lua, ...). The game also has a shader system
  (`game/shaders/*`: color_replacer, outline, actor_hueshift) if a runtime pixel shader is ever wanted.

## Proposed pipeline (bake, same atlas layout)
1. Blender 5.3.1 (installed, headless) builds Steve from the calibrated shape and poses it per frame from `calib*.json`
   (orthographic top-down camera, one heading, supersampled render, flat lighting + the painted sides).
2. Pixelation (offline): downsample to the original frame rect (area average -> alpha threshold -> palette snap to the
   game's own colours -> 1 px dark outline like the originals). A runtime shader later, only if wanted.
3. Paint the pixel art back into a copy of `bs_actor_animations.png` at the same x y w h (shared `a|b` pictures stay shared).
4. Install: the save-folder file `textures/spritesheets/bs_actor_animations.png` should shadow the exe's file, the same way
   the save-folder `main.lua` did (to verify), or the loader mounts the mod folder first. Run installs via the Terminal panel.
5. In-game tests with `um_bridge.on`: each animation test (walk, sprint, crawl, reload...) side by side, original vs new.
Open: where idle/walk/run fps comes from (not needed while timing stays untouched).

## Status: headless Blender pipeline works (2026-12-11)
`anim-lab/export_ells.py` (posed body -> JSON) -> `blender_render.py` (headless Blender 5.3.1, Workbench, orthographic top-down,
transparent, 8 px per sprite px) -> `pixelate.py` (area downsample, game palette snap from Steve's own frames, dark rim, crop to the
original rect) -> `out/blender/compare.png` (reference | pixelated | smooth). Tested on 3 frames. Next: shape search result,
then all frames, then painted sides/details (the body is still plain ellipsoids and too light/green), capsule limbs.
Note: pass ABSOLUTE output paths to Blender (a relative one landed in `C:\out`, which still holds 3 test PNGs; delete by hand).

## Look study (2026-12-11, user: aim for 95%+; toon shading not fully correct; no painted detail in the game; lines via shader)
Measured on the 56 calibration frames (`anim-lab/learn_look.py`, `stylize.py`):
- (body part, surface angle) predicts a real pixel's colour only 21% exact / 36% within tolerance (25% bin purity): the originals are
  hand-pixeled, NOT a function of part + light angle. Confirms "toon shading isn't it". 32% of real pixels are near-black.
- Stylizer v1 (per-part quantile matching to the game's colours + depth/normal line shader): silhouette IoU 0.82, colour-histogram
  match 0.59 -> 0.66 after line tuning, dark share 0.35 vs 0.32 real. Inner lines barely move the histogram match; the cap is the
  fit (IoU) and the model's part areas.
- Exact per-pixel colour agreement of 95% is not a meaningful target (it equals copying the pixels). Proposed 95% metrics:
  silhouette IoU >= 0.95 (fit), colour-distribution match >= 0.95 (per part), line/dark share within 2 points.
- Biggest lever: fit accuracy (IoU 0.82 now). Needs richer rig (hands, per-frame torso/shoulder scale, lean), better optimiser,
  and the shape search (relaunched with log `out/shape_log.txt`; the first run died silently).

## Rig status (2026-12-11, later)
- Shape search finished: mean IoU 0.858 (proportions: W 20.7, D 10.9, Ls 9.1, Lc 9.1, Hw 7.9, neck 8.0, hr 4.2, lu 9.9, lf 8.9, tl 9.2, sl 9.5).
- New `fit2.py` (CMA-ES, soft-IoU loss): refit all 56 frames -> mean 0.861 (`out/calib3.json`). The optimiser is not the bottleneck.
- Rig now has per-frame scale/shoulder width/chest roll and per-limb thickness (ar2, tr, sr, hdr, bw, bl).
- User idea: calibrate the body on the near T-pose frame (player_death_2 frame 12, upside-down, arms out, legs in a V) and pose it with
  real bones. `tpose.py` does this: IoU 0.77 (torso/legs good, arms and the leg V not yet; head outline is under blood, included via mask).
- Known weak frames: crawl 0.77-0.80, death_3 0.74, death_2 late 0.74, get_up first frame 0.72, weapon poses 0.82-0.86.

## Rig v3: single skinned mesh (2026-12-12; user: realistic bone sizes, muscular-not-stupid, ONE shape with bones for animation/ragdoll)
- Dropped the ellipsoid rig (kept as `anim-lab/out/render3d_v2_blob.py`). It could not pose a forearm up with the upper arm out, so fits cheated in depth; front-view fit of the muscular reference peaked ~0.84 IoU.
- `anim-lab/make_body.py` (headless Blender): one watertight mesh (Skin modifier + Subsurf, ~2.1k verts) + 19-bone humanoid armature
  (Hips, Spine, Chest, Neck, Head, Clavicle/UpperArm/ForeArm/Hand L+R, UpperLeg/LowerLeg/Foot L+R), automatic weights (0 unweighted verts).
  Bone lengths: anthropometric at H=51 px (thigh 12.5, shin 12.5, upper arm 9.5, forearm 7.4, hand 5.5). A-pose rest.
  Outputs `out/body/steve.blend`, `steve.glb`, front/side/top + posed previews. Pose test (arms raised, elbows bent, leg step, spine lean) deforms correctly.
- Open: shape is a clean mannequin, not Steve yet: needs muscle volumes (pecs, deltoids, calves), a better head/neck, hands/boots.
- Next: pose-fit per sprite frame through the rig (LBS in numpy from exported weights) instead of ellipsoids; then colour/line shader.

## Rig v4: user-supplied base mesh (2026-12-12; custom skin-modifier mannequin rejected as not human)
- Base: "Low-poly Male Base Mesh" (decodigo, CC-BY-4.0, credit in `anim-lab/CREDITS.md`), local copy `anim-lab/out/base/base.glb`.
- `anim-lab/make_operator.py`: scale to 51 px, weld, cut clothing edges, 19-bone rig + auto weights, extra arm/shoulder bulk,
  balaclava with eye slit, shirt, tactical vest + pouches, belt, cargo pants + thigh pockets, boots. Poses by world direction (`aim`).
  Outputs `out/operator/operator.blend`, `.glb`, previews (`sheet.png` via `sheet_op.py`).
- Next: top-down render + pixelation of posed frames; pose-fit sprite frames through this rig.

## Operator v2: painted texture sheet (2026-12-12)
- `make_operator.py`: weld -> 1x subdivision -> rig -> weights relaxed over mesh neighbours (max 4 bones, upper-arm weight faded out of the
  ribcage) -> outfit thickness/muscle -> UVs -> 1024px texture painted per texel from 3D rest position (`paint()` holds the design).
- Model's own UVs overlapped (89%), so it is re-unwrapped (smart project; islands are fragmented).
- `anim-lab/texture/operator.png` is kept if present; pass `repaint` to regenerate (overwrites hand edits).
- Open: armpits still flare a little with arms straight overhead; glossy highlights come from the preview lighting, not the texture.

## First top-down pixel test (2026-12-12)
- `anim-lab/pose_export.py` (poses the rig, exports meshes; legs flagged, since the game draws them as their own layer) and
  `anim-lab/topdown.py` (top-down raster, flat tones, palette, outline around the shape). Output `out/operator/topdown.png`.
- Open: flatter than the game's art (vest hidden under head/shoulders from above, arms are one tone); leg layer not done yet.

## Shading pass (2026-12-12)
- `anim-lab/shade.py`: hand-chosen 5-step ramps per material (plum/blue shadows, warm/teal lights), near-overhead light, occlusion from
  higher forms, form lines in the material's own dark, outline tinted dark blue / plum next to skin. Settings in `P`, swept with
  `tune_shade.py` against brightness stats only. `shade.py` output: `out/operator/shading.png`.

## Light tuning, 10 passes (2026-12-12)
- `anim-lab/opt_light.py`: tunes global light/colour settings only, scored per pixel (full credit dE<=12, none >=35, unmatched pixel = wrong).
  All 6 frames: score 0.460 -> 0.540, close pixels (dE<=15) 30.8% -> 42.8% of all, 55.2% of shared. Held-out frames 0.451 -> 0.527.
  Plateau from pass 2; silhouette overlap 77% caps it. Result in `anim-lab/light.json` (not applied to `shade.py`).
- The score rewards flat mid tones: by eye the tuned version loses the hood highlight and turns the pistol dark.

## Skin pass (2026-12-12)
- `anim-lab/skin.py` fits one 5-colour skin ramp plus arm angles per frame; result in `anim-lab/skin.json`.
  Skin score 0.369 -> 0.602 (strict, also counting missed skin: 0.593). Most of the gain came from the arm angles.
- The 0.602 fit flattens the arms to one tone. `skin_shaded.py` keeps the shading at 0.578 (`p_shaded` in skin.json).
- We draw ~40% more skin pixels than the original (86 vs 61): thinner arms are the next lever.
- The fitted arm angles live only in skin.json; `pose_export.py` still has the hand-made poses.

## Real animations (2026-12-12)
- Quaternius Universal Animation Library 1 + 2 (CC0, 43 actions each), GLBs unpacked to `anim-lab/out/packs/` (git-ignored).
- `anim_export.py` retargets an action onto the operator rig; `anim_gif.py` renders the top-down GIF with the skin-pass shading.
  First test: `Walk_Loop`, 14 frames, `out/operator/walk.gif`. Boot ramp changed to near-black (the brown one flashed orange).

## Arms in the walk (2026-12-12)
- Wrist strap removed from the texture; arms slimmed in `make_operator.py` (`SLIM`: upper .95, forearm .87, hand .80).
- The outline around skin nearly doubled the arms (47 px of 3D area drawn as 91). `p_anim` in skin.json drops it and
  shades a lit and a shadow flank (`sk_side`). Check with `hand_size.py`. Pre-change files: `anim-lab/out/before_slim/`.

## Leg border (2026-12-12)
- The outline sat outside the shape. For pants/boots it now sits on the edge pixels (`rim_in=2` in `p_anim`); legs alone went
  from 199 px / row width 8 toward the game's 102 px / 6. Upper body keeps the outside border (already narrower than the game). `body_size.py` checks.

## Colours (2026-12-12)
- `colours.py` -> `p_col` in skin.json: ramps built from the ten colours of the game's own walk, light fitted to the game's colour mix
  (upper body 71% -> ~95%). Shoulders widened 2 px a side (`WIDE` in make_operator.py), teal shoulder band added. Original walk motion kept
  (user prefers it; `TWIST`/`TUCK` in anim_export.py default to off). `vs_game.py` renders ours beside the game.
- Head tipped back 42 degrees in the walk (`HEADUP` in anim_export.py) with a bigger mask opening, drawn as flat light skin with eyes.
- User preferred the smooth shading over the game-palette version: GIFs use `p_anim` again (`p_col` kept in skin.json, `colours.py`).
  Shoulder band removed; head tilt, face stamp and wider shoulders kept.
- The head is now drawn as a small 7x7 pixel sprite (balaclava with a 3 px opening) placed on the 3D head; see `draw.py`.
- Vest is now its own layer (`VEST_OUT` in make_operator.py): torso faces copied, pushed out 0.22 px (0.6 on the shoulders), dark rim; sprite adds a
  thin shadow on the t-shirt beside it.
- User dropped the drawn head sprite and the head tilt (`HEADUP`/`HEADFWD` default 0); legs thickened to 1.04 with the normal
  half-in border (`rim_in=0`).
- Runs (`Sprint_Loop`, `Jog_Fwd_Loop`): arm width 0.3, reach 0.8 (`SPREAD`/`TUCK` in anim_export.py). `sliders.py` builds the picker.
- Leg stride per clip (`STRIDES` in anim_export.py, chosen with `leg_sliders.py`): walk 0.5, jog 0.3, sprint 0.45, climb 0.3.
- Held guns: `anim-lab/guns.py` (simplified 7 guns, two-bone IK; `GUN=<name>` for anim_export.py). `sh anim-lab/guns_render.sh` renders all idles and the sheet beside the game.
- Gun models and materials live in `anim-lab/gunart.py` (drawn as their own layer over the body, by height). `python gunart.py` renders the model sheet.
- Armed walk and sprint: `sh anim-lab/gun_move.sh m4`. With a gun the clip shoulder swing is mostly removed (`SWAY` in guns.py) and the gun is anchored to the shoulders.
- Armed sprint carry (`MOVES` in guns.py): muzzle 28 deg down, angled across, swaying with the stride.

## Real-time 3D player in game (research only, nothing built or run)
- IV3 is LÖVE 11.4 (love.dll). That has custom-vertex meshes, vertex shaders, depth canvases and multiple render targets: enough.
- Player: `playerAvatar` (player/player_avatar.lua), sections LEGS (height 100) and TORSO (190), drawn as sprites in the
  actor sprite batches, translucent world pass (world_renderer.lua drawStage). It has hideSprites / unhideSprites.
- Those batches can have normal maps (`worldNormals`), so a model that also outputs normals could take the game's lights.
  Not checked: whether the player's batch uses one, and how its shadow and outline batches would follow.
- Camera zoom is a whole number 1..10, so one game pixel is a zoom x zoom block on screen.
- Our model: 7,565 verts, 14,612 triangles, 19 bones, up to 7 weights per vertex, one 1024 px texture.
- Route: export mesh + clips to our own file (LÖVE reads no glTF) -> skin in a vertex shader into a supersampled
  canvas with depth -> pixelate shader (the rules in draw.py / gunart.py) -> draw at the player's spot.
- Mod written: `anim-lab/mod/um_player3d/` (data from `python anim-lab/export_game.py`). NOT yet installed or run.
- 2026-12-12: mod installed and run in IV3. Renderer matches Python render; level loaded from latest save via test bridge (`anim-lab/mod/relay.ps1`). Fixed: `render` name clash, unarmed idle id (player.ANIM_UNARMED_IDLE), game sprite not fully hidden. Checked in game: game sprite fully hidden, own shadow batch, standing idle. Also fixed: idle pose data was freed while in use. Not checked: level change (batches are remade per avatar), turning while moving, prone/walk T pose looks.
- 2026-12-12: ghost (avatar drawOutline/drawTorso) now drawn from our model; placement fixed (anim x/y already include offsets; separate T-pose head anchor). Checked in game: centred on the character position; ghost paints our model.
- 2026-12-12: unarmed walk in game (Walk_Loop 16 frames, in step with the game legs; legs turn toward movement in 15 degree steps; game reverses the cycle when backing up). Angle note: getDrawVelocityAngle is 0=east, so up-based heading = velocity + 90; getAngleRotation is already up-based. Checked in game.
- 2026-12-12: goons (owner.class "goon") drawn as one plain 3D model in T pose (make_operator.py "goon" variant, export_goon.py -> goon.bin/goon_matid.png/goon.lua). Goons use the playerAvatar class, so the hooks go on playerAvatar. Checked in game with two goons; dead or unconscious goons not checked.
- 2026-12-12: goon calm one-handed idle ("goon_slow_*_idle*") in 3D: bladed stance, canted pistol, 13-frame breathing (goon_pose.py -> goon_idle.bin, goon_gun.bin). Other goon states still T pose; all one-handed guns use the same pistol model.

## Goon ragdoll (2026-12-12)
`files/ragdoll.lua` (physics) + the goon section of `renderer.lua`: a dead goon starts from the picture last drawn and falls
away from the shot; each body is re-rendered into its own cell until it settles. Point weights after body-part weight tables,
soft joint limits, springy muscle tone toward NASA's neutral body posture (ideas from Lincoln Margison, "Improving ragdolls
forever"). Tuning: `tone` in muscles(), SOFT, LIMIT, KICK, the joint tables. Walls and furniture: shapes with the WALL or OBJECT bit are read from the game's physics world at death
(all count as full height). Not done:
bodies under props, unconscious (knocked out) goons, later hits on a body.

Two styles (`STYLES` in ragdoll.lua): `dead` = knees buckle with feet planted (0.4 s), then the torso topples, little muscle
tone; `out` (knocked out) = the softer fall. Death blood pools are kept under the chest while the body falls; a knocked-out
goon who wakes is drawn standing again; a carried body follows the goon.

## Goon look: bandit1 (2026-12-12)
The goon model copies the game's `bandit1`: bald, olive shirt open on a bare chest, short sleeves, brown trousers, grey boots,
colour ramps taken from its sprites (`export_goon.py`), leaner than the player model (`WIDE` 1.0 instead of 2.0). Open: the
shading does not match the game's art yet.

## Goon shading (2026-12-12)
`anim-lab/goon_preview.py` draws any forced pose offline (the renderer's passes in numpy, the ragdoll in the game's own
Lua DLL), so shading work needs no game run. `fit` takes the ramps from the bandit1 sprites' own colours and sets each
material's thresholds so it has the same mix of shades, separately for standing (`cuts`) and lying (`cutsDown`).
`check` previews poses the fit never saw. `export_goon.py` runs the fit at the end. The player model is unchanged.

## Goon muscles (2026-12-12)
The goon's base is now "male body (male3)" (CC-BY, in CREDITS.md), decimated, with no added exaggeration (Tim found it comedic, and the anatomy study base more so),
grooves baked into the green channel of `goon_matid.png` and lit by `cavity`, and the sprites' build: slightly
shorter legs and bigger head. `goon_preview.py` also poses the model like the game's five death frames
(`out/goon/matched.png`). Build: `python export_goon.py <male_body_male3.glb>`. The player model is unchanged.

## Goon bases (2026-12-12)
Tim is swapping base models until one looks right, each used as shaped (no added muscle or proportion changes), with only
clothes and skin painted on. Rejected: male3. Current: the anatomy study. Also built: "Male body" (headless, given a plain
head) and "Stylized male". Joints per base are in `GOON_BASES` in `make_operator.py`; `export_goon.py <file.glb>` builds one,
`goon_bases.py name:Label ...` shows the builds kept in `out/goon/bases/` beside the game's death frames.

**Chosen (2026-12-12):** male3 with the sprite proportions, head lowered and collar raised to match the death frames:
`python export_goon.py <male_body_male3.glb> build`. The `build` word adds the proportion changes on top of any base.

**Shoulders (2026-12-12):** the collarbone lifts with a raised arm and reaches with a forward one (`SHRUG_UP`, `SHRUG_FWD` in
`ragdoll.lua`, the same in `goon_pose.py` and `make_operator.py`), and the goon's skin weights around the shoulder are
smoothed. Any new goon animation needs the same collarbone movement. The ragdoll part applies to Steve too.

## Fitted goon body (2026-12-12, `anim-lab/fit/`)
Starts from plain tubes fused into one connected mesh (`simple_base.py`, not male3: Tim's call). `refine.py` applies the
things learned one at a time and keeps each only if the per-pixel score against the bandit1 frames rises (death5 and the run
frame are never trained on). `export.py` writes the game files to `out/goon/fit/export/`; `yardstick.py` scores any built goon
the same way. Needs `renderer.lua` and `ragdoll.lua` from the repo (21 bones: two for the open shirt's sides).
Result: 65 trained / 56 unseen, the male3 build 59 / 52. Clothing edges are cut into the mesh (smooth first, then cut); `settle.py` refits poses and shading after a build change. The open shirt has never gained. Installed 2026-12-12 (male3 build saved in `out/goon/fit/male3_backup/`).

## Muscles and Steve's jaw (2026-12-12)
- `fit/muscles.py` presses the anatomy study's muscle shape onto the goon, ten body parts, three strengths each: none raised the
  per-pixel score (65.0 on trained frames before and after), so none are in the goon.
- `fit/steve_head.py` makes Steve's head narrower with a harder jaw (from `out/goon/fit/steve_backup/model.bin` into
  `out/goon/fit/steve_head/`). That first version was rejected.
- Tim picked head 3 (angular jaw) of five (`fit/steve_heads.py`), then had the face repainted: eyes in the sockets, eyebrows,
  nothing on the ears. Installed 2026-12-12 (old model: `out/goon/fit/steve_backup/model.bin`). `export_game.py` now applies it.
- Neck band painted out (it read as a line along the new jaw); installed.
- Steve's colours and outfit fitted to his death frames (`fit/steve_paint.py`, result in `out/goon/fit/steve_paint/`):
  per-pixel 48 -> 59 on the six frames used, 52 -> 64 on deaths 5 and 6. NOT installed: waiting on Tim's look.
- Steve's outfit from the game's artwork (`anim-lab/fit/steve_art.py`; gear tries in `out/goon/fit/steve_art/`), gear wrapped onto the
  body, brown boots with darker sole, no chest strap. NOT installed. Colouring is the next step (per surface, iterated, matching
  the mix of dark and light pixels).
- Found: the installed Steve's back plate is weighted to the thighs and hips and flares out when walking. `steve_art.steady()`
  rebinds the torso to spine/chest; the installed model still has the fault.
- The old vest (separate shell plus five plates) is stripped from Steve's torso and its paint wiped before the new gear goes on
  (`steve_art.strip`). Still not installed.
- Coloured surface by surface (`fit/steve_colour.py` -> `out/goon/fit/steve_art/colour.json`): shades from the sprites' own 21-colour
  palette, shade limits tuned over 30 rounds to the sprites' share of each, standing and lying. Still not installed; installing needs
  per-surface shade limits for Steve in `renderer.lua`, skin following them (flatSkin off), and a material swatch for the pouches.
- Thigh strap now hugs the leg (`steve_art.hug`) in the dark cloth colour; back cross is its own two materials (lighter face, black
  edges, 8 and 9) so it shows as in the sprites. Colour limits also trained per pixel on death 1, 4, 8: 58.0 -> 59.0 there, 52.8 -> 53.1
  on the others. What holds it back is the pose not lining up, more than the colours.
- Installed the new Steve (`fit/steve_install.py` -> data/steve.bin, steve_matid.png, steve.lua; renderer.lua uses them when
  present). Self-test in the game passed. Undo: delete steve.lua, or restore `out/goon/fit/steve_backup/installed_before_new_steve`.

## Later: capture point IK for keeping characters upright (LOW PRIO, not started; added 2026-12-27)
Try capture point stepping plus leg IK so characters keep their balance when pushed or hit, instead of only while dying.
- Idea: the capture point is where a foot has to land to stop the fall: `centre of mass + velocity * sqrt(height / gravity)`.
  While it is over the feet, lean back with the hips and trunk; once it leaves them, step to it and place the leg with IK.
- Already there: `balance()` in `ragdoll.lua` works this point out (`px, py`) and steps toward it, at most 3 steps, only for a
  goon dying on his feet. `pose.lua` has the two-bone IK (`M.ik`) and `gait.lua` keeps planted feet in place.
- To try: reuse that for living characters (goons and Steve) as a stagger on top of the normal animation, falling over to the
  ragdoll when no reachable step can catch him.
