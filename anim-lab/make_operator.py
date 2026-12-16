"""Rig + dress the base mesh as the operator. blender -b -P make_operator.py -- <base.glb> <abs out dir>
   Base: "Low-poly Male Base Mesh" by decodigo, CC-BY-4.0 (see CREDITS.md). Units: sprite px, H = 51, faces -Y, left = +X."""
import bpy, bmesh, sys, math, os
import numpy as np
from mathutils import Vector, Matrix
argv = sys.argv[sys.argv.index("--") + 1:]; glb, out = argv[:2]; REPAINT = "repaint" in argv; GOON = "goon" in argv; BUILD = "build" in argv       # build: push the goon toward the sprites' proportions       # goon: the plain enemy, no balaclava, vest or pouches
TEX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "texture", "goon.png" if GOON else "operator.png")
H = 51.0
# The goon's base, picked by the file's name. Each is used as it is shaped; only its joints are written down here (fractions of H).
GOON_BASES = {
    "anatomy_study": dict(      # "Anatomy study 2.0 Basemesh Human Male Body" by zeroran: arms hang close to the body
        trunk=dict(pelvis=(0, .01, .53), spine=(0, 0, .60), chest=(0, .015, .70), neckbase=(0, .03, .815), neck=(0, .015, .868), headtop=(0, .01, 1.0)),
        limbs=dict(shoulder=(.115, .045, .79), elbow=(.143, .062, .645), wrist=(.176, -.002, .512), fingers=(.175, -.025, .425),
                   hip=(.048, .01, .515), knee=(.054, .004, .29), ankle=(.050, .038, .055), toe=(.06, -.045, .012)),
        ribs=(0.085, 0.035), touching=True),   # where the upper arm's pull on the ribcage fades in: the arms touch the sides
    "male_body_male3": dict(    # "male body (male3)" by tukuru_kunn: A pose
        trunk=dict(pelvis=(0, -.005, .53), spine=(0, -.015, .60), chest=(0, 0, .70), neckbase=(0, .005, .815), neck=(0, -.005, .868), headtop=(0, -.02, 1.0)),
        limbs=dict(shoulder=(.122, .005, .79), elbow=(.222, -.004, .668), wrist=(.312, -.038, .578), fingers=(.365, -.043, .532),
                   hip=(.058, 0, .515), knee=(.070, -.02, .29), ankle=(.080, -.005, .062), toe=(.095, -.085, .012)),
        ribs=(0.055, 0.06)),
    "male_body": dict(          # "Male body" by Chin Eeyang: it has no head, so a plain one is put on the neck
        trunk=dict(pelvis=(0, .04, .515), spine=(0, .02, .58), chest=(0, .018, .68), neckbase=(0, .03, .79), neck=(0, .025, .85), headtop=(0, .015, 1.0)),
        limbs=dict(shoulder=(.125, .02, .755), elbow=(.180, .030, .625), wrist=(.218, -.015, .505), fingers=(.235, -.035, .43),
                   hip=(.050, .035, .50), knee=(.068, .040, .285), ankle=(.090, .062, .05), toe=(.097, -.02, .012)),
        ribs=(0.07, 0.05), top=0.868, head=dict(centre=(0, .012, .928), radii=(.055, .064, .072)), remesh=True),
    "body_blockingstylized_male": dict(   # "Body blocking, Stylized Male" by Nooxy: separate muscle pieces, fused by the remesh
        trunk=dict(pelvis=(0, .02, .53), spine=(0, .015, .60), chest=(0, .01, .70), neckbase=(0, .025, .82), neck=(0, .03, .865), headtop=(0, .01, 1.0)),
        limbs=dict(shoulder=(.115, .022, .79), elbow=(.168, .018, .665), wrist=(.235, -.025, .565), fingers=(.27, -.065, .50),
                   hip=(.047, .018, .52), knee=(.052, .028, .29), ankle=(.048, .038, .055), toe=(.062, -.045, .012)),
        ribs=(0.055, 0.06), remesh=True),
}
base = {}
if GOON:
    name = os.path.splitext(os.path.basename(glb))[0]
    base = next((GOON_BASES[k] for k in sorted(GOON_BASES, key=len, reverse=True) if name.startswith(k)), None)
    if os.path.exists(glb + ".joints.json"):                                  # a base of our own brings its joints along
        import json; base = json.load(open(glb + ".joints.json"))
    if base is None: raise SystemExit("no joints written down for " + glb + ": add it to GOON_BASES")
bpy.ops.wm.read_factory_settings(use_empty=True)
if glb.endswith(".obj"): bpy.ops.wm.obj_import(filepath=glb, up_axis="Z", forward_axis="Y")
else: bpy.ops.import_scene.gltf(filepath=glb)
meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
for o in meshes: mw = o.matrix_world.copy(); o.parent = None; o.matrix_world = mw
body = meshes[0]
bpy.ops.object.select_all(action="DESELECT")
for o in meshes: o.select_set(True)
bpy.context.view_layer.objects.active = body
if len(meshes) > 1: bpy.ops.object.join()                                    # a big download comes in pieces
for o in list(bpy.context.scene.objects):
    if o != body: bpy.data.objects.remove(o)
bpy.context.view_layer.objects.active = body; body.select_set(True); bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
me = body.data
if GOON:                                                                     # downloads do not stand on the origin
    c = np.empty(len(me.vertices) * 3); me.vertices.foreach_get("co", c); c = c.reshape(-1, 3)
    me.transform(Matrix.Translation((-(c[:, 0].max() + c[:, 0].min()) / 2, 0, -c[:, 2].min())))
s = H * base.get("top", 1.0) / max(v.co.z for v in me.vertices); me.transform(Matrix.Scale(s, 4)); me.materials.clear(); body.name = "Operator"
if "head" in base:
    bm = bmesh.new(); bm.from_mesh(me); h = base["head"]
    bmesh.ops.create_icosphere(bm, subdivisions=5, radius=1.0, matrix=Matrix.Translation(Vector(h["centre"]) * H) @ Matrix.Diagonal((*(Vector(h["radii"]) * H), 1.0)))
    bm.to_mesh(me); bm.free()
if base.get("remesh"):                                                       # one watertight skin, so it can be weighted
    md = body.modifiers.new("Remesh", "REMESH"); md.mode = "VOXEL"; md.voxel_size = 0.22
    bpy.ops.object.modifier_apply(modifier="Remesh")

# weld the glTF split verts, then subdivide once (before weighting, so weights are computed on the final surface)
bm = bmesh.new(); bm.from_mesh(me); bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=0.02); bmesh.ops.recalc_face_normals(bm, faces=bm.faces); bm.to_mesh(me); bm.free()
if GOON: sub = body.modifiers.new("Sub", "DECIMATE"); sub.ratio = min(1.0, 9000 / len(me.vertices))        # 18k triangles keeps the muscles and stays small
else: sub = body.modifiers.new("Sub", "SUBSURF"); sub.levels = 1; sub.render_levels = 1
bpy.context.view_layer.objects.active = body; bpy.ops.object.modifier_apply(modifier="Sub")

# ---------- skeleton (joint positions read off the mesh, as fractions of H) ----------
J = {}
def P(x, y, z): return Vector((x, y, z)) * H
def L(n, x, y, z): J[n + ".L"] = P(x, y, z); J[n + ".R"] = P(-x, y, z)
J.update(pelvis=P(0, .005, .53), spine=P(0, .005, .60), chest=P(0, 0, .70), neckbase=P(0, .01, .815), neck=P(0, 0, .868), headtop=P(0, 0, 1.0))
L("shoulder", .112, .01, .79); L("elbow", .205, .015, .652); L("wrist", .278, -.005, .528); L("fingers", .322, -.02, .455)
L("hip", .062, .005, .515); L("knee", .097, 0, .29); L("ankle", .152, .04, .055); L("toe", .17, -.07, .012)
RIBS = base.get("ribs", (0.055, 0.06))
if GOON:
    J.update({n: P(*v) for n, v in base["trunk"].items()})
    for n, v in base["limbs"].items(): L(n, *v)
BONES = [("Hips", None, "pelvis", "spine"), ("Spine", "Hips", "spine", "chest"), ("Chest", "Spine", "chest", "neckbase"), ("Neck", "Chest", "neckbase", "neck"), ("Head", "Neck", "neck", "headtop")]
for q in "LR":
    BONES += [(f"Clavicle.{q}", "Chest", "neckbase", f"shoulder.{q}"), (f"UpperArm.{q}", f"Clavicle.{q}", f"shoulder.{q}", f"elbow.{q}"), (f"ForeArm.{q}", f"UpperArm.{q}", f"elbow.{q}", f"wrist.{q}"),
              (f"Hand.{q}", f"ForeArm.{q}", f"wrist.{q}", f"fingers.{q}"), (f"UpperLeg.{q}", "Hips", f"hip.{q}", f"knee.{q}"), (f"LowerLeg.{q}", f"UpperLeg.{q}", f"knee.{q}", f"ankle.{q}"), (f"Foot.{q}", f"LowerLeg.{q}", f"ankle.{q}", f"toe.{q}")]
arm = bpy.data.armatures.new("Rig"); rig = bpy.data.objects.new("Rig", arm); bpy.context.scene.collection.objects.link(rig)
bpy.context.view_layer.objects.active = rig; bpy.ops.object.mode_set(mode="EDIT")
for n, par, h, t in BONES: b = arm.edit_bones.new(n); b.head = J[h]; b.tail = J[t]
for n, par, h, t in BONES:
    if par: arm.edit_bones[n].parent = arm.edit_bones[par]
bpy.ops.object.mode_set(mode="OBJECT")
bpy.ops.object.select_all(action="DESELECT"); body.select_set(True); rig.select_set(True); bpy.context.view_layer.objects.active = rig
bpy.ops.object.parent_set(type="ARMATURE_AUTO")

# ---------- weight painting: relax the automatic weights so joints bend smoothly ----------
names = [g.name for g in body.vertex_groups]
def read_weights():
    W = np.zeros((len(me.vertices), len(names)))
    for v in me.vertices:
        for g in v.groups: W[v.index, g.group] = g.weight
    return W
link = [[] for _ in me.vertices]
for e in me.edges: a, b = e.vertices; link[a].append(b); link[b].append(a)
Wt = read_weights()
for _ in range(4): Wt = np.array([0.5 * Wt[i] + 0.5 * Wt[link[i]].mean(0) for i in range(len(Wt))])     # relax over mesh neighbours
# keep upper-arm influence out of the ribcage, so raising the arms does not balloon the chest
pos = np.array([v.co[:] for v in me.vertices]) / H
fade = np.clip((np.abs(pos[:, 0]) - RIBS[0]) / RIBS[1], 0.08, 1.0); fade[(pos[:, 2] > 0.84) | (pos[:, 2] < 0.45)] = 1.0
for j, n in enumerate(names):
    if n.startswith("UpperArm"): Wt[:, j] *= fade
if base.get("touching"):
    # arms against the sides: a vertex belongs to whichever it is closer to ALONG the skin, not through the gap
    import heapq
    X = np.array([v.co[:] for v in me.vertices])
    def to_segment(a, b): d = b - a; t = np.clip((X - a) @ d / (d @ d), 0, 1); return np.linalg.norm(X - a - t[:, None] * d, axis=1)
    arm_core = np.zeros(len(X), bool)
    for q in "LR":
        S, E, Wr, F = (np.array(J[f"{n}.{q}"]) for n in ("shoulder", "elbow", "wrist", "fingers"))
        arm_core |= (np.minimum.reduce([to_segment(S + 0.45 * (E - S), E), to_segment(E, Wr), to_segment(Wr, F)]) < 0.02 * H) & (np.abs(X[:, 0]) > 0.115 * H)
    body_core = (np.abs(X[:, 0]) < 0.055 * H)
    dist = np.full(len(X), np.inf); side = np.zeros(len(X), int); queue = []
    for i in np.nonzero(arm_core | body_core)[0]: dist[i] = 0; side[i] = 1 if arm_core[i] else 2; queue.append((0.0, int(i)))
    heapq.heapify(queue)
    while queue:
        d, i = heapq.heappop(queue)
        if d > dist[i]: continue
        for k in link[i]:
            nd = d + float(np.linalg.norm(X[k] - X[i]))
            if nd < dist[k]: dist[k] = nd; side[k] = side[i]; heapq.heappush(queue, (nd, k))
    arm_bone = np.array([n.split(".")[0] in ("UpperArm", "ForeArm", "Hand") for n in names])
    shoulder_joint = X[:, 2] > 0.74 * H                                        # up here the two really do blend
    Wt[np.ix_((side == 2) & ~shoulder_joint, arm_bone)] = 0
    Wt[np.ix_((side == 1) & ~shoulder_joint, ~arm_bone)] = 0
    for i in np.nonzero(Wt.sum(1) < 1e-6)[0]:                                  # nothing left: its own side's nearest bone
        Wt[i, names.index("ForeArm.L" if X[i, 0] > 0 else "ForeArm.R") if side[i] == 1 else names.index("Spine")] = 1.0
    print("split arms from sides:", int((side == 1).sum()), "arm verts")
if GOON:
    # the skin over the shoulder gives gradually, from the neck to halfway down the upper arm
    X = np.array([v.co[:] for v in me.vertices]) / H
    near = np.min([np.linalg.norm(X - np.array(J[f"shoulder.{q}"]) / H, axis=1) for q in "LR"], axis=0)
    mix = np.clip((0.17 - near) / 0.07, 0, 1)[:, None]; soft = Wt
    for _ in range(150): soft = np.array([0.5 * soft[i] + 0.5 * soft[link[i]].mean(0) for i in range(len(soft))])
    Wt = Wt * (1 - mix) + soft * mix
for i in range(len(Wt)):
    Wt[i][np.argsort(Wt[i])[:-4]] = 0; Wt[i] /= max(Wt[i].sum(), 1e-9)                                  # max 4 bones per vertex
    for j, g in enumerate(body.vertex_groups):
        if Wt[i, j] > 1e-4: g.add([i], float(Wt[i, j]), "REPLACE")
        else: g.remove([i])
for md in body.modifiers:
    if md.type == "ARMATURE": md.use_deform_preserve_volume = True     # Blender renders only; glTF exports linear skinning
ARM = [i for i, n in enumerate(names) if n.split(".")[0] in ("UpperArm", "ForeArm", "Hand")]
HEAD = [i for i, n in enumerate(names) if n in ("Head", "Neck")]
def weights():
    W = np.zeros((len(me.vertices), len(names)))
    for v in me.vertices:
        for g in v.groups: W[v.index, g.group] = g.weight
    return W
print("unweighted verts:", sum(1 for v in me.vertices if not v.groups), "of", len(me.vertices))

# ---------- the design, as a function of 3D rest position (this is what gets painted into the texture) ----------
COL = dict(skin=(196, 138, 104), balaclava=(30, 70, 82), hood_hi=(44, 118, 116), shirt=(30, 38, 54), vest=(40, 66, 112), vest_hi=(54, 86, 138), teal=(44, 124, 120),
           webbing=(17, 21, 31), pants=(36, 52, 68), patch=(27, 39, 53), belt=(18, 18, 22), buckle=(92, 96, 108), boot=(112, 76, 48), boot_hi=(140, 100, 66), sole=(34, 26, 22),
           eye=(34, 22, 20), pocket=(44, 64, 84), g_shirt=(89, 99, 67), g_trim=(54, 54, 40), g_pants=(71, 46, 46), g_shoe=(78, 74, 78), g_sole=(46, 42, 52))
KEYS = list(COL); ID = {k: i for i, k in enumerate(KEYS)}
def paint_goon(p, n, arm, headw):
    X, Y, Z = p[:, 0] / H, p[:, 1] / H, p[:, 2] / H; aX = np.abs(X); front = n[:, 1] < -0.3; side = np.sign(X) + (X == 0)
    c = np.full(len(p), ID["skin"])
    def put(mask, name): c[mask] = ID[name]
    is_arm = (arm > 0.5) & (Z < 0.82); torso = ~is_arm
    low = 0.865 if BUILD else 0.835
    head = ((Z > low) & (aX < 0.045)) | ((headw > 0.6) & (Z > low - 0.035))    # neck and head; the rest up there is shoulder
    put(torso & ~head & (Z >= 0.515) & (Z < 0.88), "g_shirt")
    put(torso & (Z < 0.515), "g_pants")
    put(torso & (Z >= 0.515) & (Z < 0.54), "belt")
    put(Z < 0.10, "g_shoe"); put(Z < 0.018, "g_sole")                                                        # boots
    # the shirt hangs open: bare chest in a strip that narrows to the belt, with a darker edge either side
    open_w = 0.012 + 0.030 * np.clip((Z - 0.54) / 0.28, 0, 1)
    chest = torso & ~head & front & (Z >= 0.54) & (Z < 0.88)
    put(chest & (aX < open_w + 0.011), "g_trim"); put(chest & (aX < open_w), "skin")
    put(torso & ~head & (Z >= 0.54) & (Z < 0.565), "g_trim")                                                  # hem
    put(head & front & (((aX - 0.019) / 0.009) ** 2 + ((Z - 0.933) / 0.005) ** 2 < 1), "eye")
    t = np.zeros(len(p))
    for s in (1, -1):
        q = "L" if s > 0 else "R"; S = np.array(J["shoulder." + q]) / H; E = np.array(J["elbow." + q]) / H; d = E - S
        m = side == s; t[m] = ((p[m] / H - S) @ d) / (d @ d)
    put(is_arm, "skin"); put(is_arm & (t < 0.50), "g_shirt"); put(is_arm & (np.abs(t - 0.50) < 0.045), "g_trim")
    return c, is_arm, t
def paint(p, n, arm, headw):
    """p, n: (N,3) rest position / normal. arm, headw: (N,) summed bone weights. Returns colour ids."""
    if GOON: return paint_goon(p, n, arm, headw)
    X, Y, Z = p[:, 0] / H, p[:, 1] / H, p[:, 2] / H; aX = np.abs(X); front = n[:, 1] < -0.3; side = np.sign(X) + (X == 0)
    c = np.full(len(p), ID["shirt"])
    def put(mask, name): c[mask] = ID[name]
    is_arm = (arm > 0.5) & (Z < 0.82)
    torso = ~is_arm
    # trousers, belt, boots
    put(torso & (Z < 0.515), "pants")
    put((np.abs(Z - 0.392) < 0.004) & (aX > 0.095) & torso, "webbing")                                     # thigh pocket flap
    put((Z > 0.262) & (Z < 0.335) & front & torso, "patch")                                                # knee patch
    put((np.abs(Z - 0.262) < 0.0035) & front & torso, "webbing"); put((np.abs(Z - 0.335) < 0.0035) & front & torso, "webbing")
    put(torso & (Z >= 0.515) & (Z < 0.548), "belt")
    put(front & (aX < 0.018) & (np.abs(Z - 0.531) < 0.011), "buckle")
    put(Z < 0.135, "boot")
    put(Z < 0.018, "sole")
    # vest: clean armholes (circle round the shoulder joint) and a neckline, with a dark trim
    d_sh = np.hypot(aX - 0.112, Z - 0.79)
    body_v = torso & (Z >= 0.575) & (Z < 0.805) & (d_sh > 0.047) & (aX < 0.15)
    strap = torso & (Z >= 0.805) & (Z < 0.853) & (aX > 0.028) & (aX < 0.075) & (headw < 0.6)
    v = body_v | strap
    put(v, "vest")
    put(v & (Z > 0.715) & (Z < 0.79) & (aX > 0.012), "vest_hi")                                            # chest plates
    for row in (0.598, 0.628, 0.658): put(v & (np.abs(Z - row) < 0.0045) & (aX < 0.11), "webbing")          # molle rows
    put(v & (aX < 0.0045), "webbing")                                                                      # zip
    put(v & (np.abs(Z - 0.712) < 0.0045), "webbing")
    put(v & front & (aX > 0.03) & (aX < 0.062) & (np.abs(Z - 0.752) < 0.007), "teal")
    put(v & ((Z < 0.587) | ((d_sh < 0.058) & (Z < 0.81))), "webbing")
    put(strap & ((aX < 0.036) | (aX > 0.067)), "webbing")
    # balaclava and face
    hood = ((Z > 0.832) & (aX < 0.085)) | ((headw > 0.6) & (Z > 0.80))
    put(hood, "balaclava")
    put(hood & (np.abs(Z - 0.868) < 0.004), "webbing")                                                     # neck fold
    put(hood & (Z > 0.962) & (aX < 0.035), "hood_hi")
    slit = hood & (n[:, 1] < -0.35) & (((X / 0.053) ** 2 + ((Z - 0.928) / 0.025) ** 2) < 1)
    rim = hood & (n[:, 1] < -0.3) & (((X / 0.060) ** 2 + ((Z - 0.928) / 0.031) ** 2) < 1)
    put(rim, "webbing"); put(slit, "skin")
    put(slit & (((aX - 0.019) / 0.009) ** 2 + ((Z - 0.933) / 0.005) ** 2 < 1), "eye")
    # arms: short sleeve cut square to the upper arm, then bare skin
    t = np.zeros(len(p))
    for s in (1, -1):
        S = np.array([0.112 * s, 0.01, 0.79]); E = np.array([0.205 * s, 0.015, 0.652]); d = E - S
        m = side == s; t[m] = ((p[m] / H - S) @ d) / (d @ d)
    put(is_arm, "skin"); put(is_arm & (t < 0.42), "shirt"); put(is_arm & (np.abs(t - 0.44) < 0.04), "webbing")
    return c, is_arm, t

# ---------- give the outfit some thickness and the arms some muscle ----------
W = weights(); P0 = np.array([v.co[:] for v in me.vertices]); N0 = np.array([v.normal[:] for v in me.vertices])
reg, is_arm, t_up = paint(P0, N0, W[:, ARM].sum(1), W[:, HEAD].sum(1))
Z0 = P0[:, 2] / H
grow = np.full(len(P0), 0.3)
grow[(Z0 < 0.515) & ~is_arm] = 0.95 if GOON else 0.55; grow[(Z0 < 0.135)] = 0.7; grow[(Z0 > 0.575) & (Z0 < 0.80) & ~is_arm] = 0.95; grow[Z0 > 0.832] = 0.4
upper = np.array([W[:, [i for i, n in enumerate(names) if n.startswith(k)]].sum(1) for k in ("UpperArm", "ForeArm", "Hand")])
grow = np.where(is_arm, upper[0] * 1.3 + upper[1] * 0.85 + upper[2] * 0.3 + (1 - upper.sum(0)) * 0.7, grow)
nb = [[] for _ in me.vertices]
for e in me.edges: a, b = e.vertices; nb[a].append(b); nb[b].append(a)
if GOON: grow = np.where(Z0 < 0.10, 0.3, 0.0)                                       # clothes are paint only; boots get a little bulk
if BUILD: grow = np.where(Z0 < 0.10, 0.6, np.where(Z0 < 0.515, 0.45, 0.25))
for _ in range(3): grow = np.array([0.5 * grow[i] + 0.5 * grow[nb[i]].mean() for i in range(len(grow))])   # no lumps
P1 = P0 + N0 * grow[:, None]
SLIM = dict(UpperArm=0.95, ForeArm=0.87, Hand=0.80, UpperLeg=1.04, LowerLeg=1.04, Foot=1.0)                          # limb thickness relative to the base mesh + outfit
if GOON: SLIM = dict.fromkeys(SLIM, 1.0)                                              # the base's own limbs
if BUILD: SLIM.update(UpperArm=1.08, ForeArm=1.10)
for q in "LR":
    for bone, a, b in (("UpperArm", "shoulder", "elbow"), ("ForeArm", "elbow", "wrist")):
        A = np.array(J[f"{a}.{q}"]); d = np.array(J[f"{b}.{q}"]) - A; d /= np.linalg.norm(d)
        rel = P1 - A; radial = rel - (rel @ d)[:, None] * d
        P1 -= radial * ((1 - SLIM[bone]) * W[:, names.index(f"{bone}.{q}")])[:, None]
    for bone, a, b in (("UpperLeg", "hip", "knee"), ("LowerLeg", "knee", "ankle")):
        A = np.array(J[f"{a}.{q}"]); d = np.array(J[f"{b}.{q}"]) - A; d /= np.linalg.norm(d)
        rel = P1 - A; radial = rel - (rel @ d)[:, None] * d
        P1 -= radial * ((1 - SLIM[bone]) * W[:, names.index(f"{bone}.{q}")])[:, None]
    An = np.array(J[f"ankle.{q}"])                                           # boot: smaller, anchored at the ankle, sole kept on the ground
    low = P1[:, 2].copy()
    P1 -= (P1 - An) * ((1 - SLIM["Foot"]) * W[:, names.index(f"Foot.{q}")])[:, None]; P1[:, 2] = low
    Wr = np.array(J[f"wrist.{q}"])                                           # hand: smaller in every direction, anchored at the wrist
    P1 -= (P1 - Wr) * ((1 - SLIM["Hand"]) * W[:, names.index(f"Hand.{q}")])[:, None]
me.vertices.foreach_set("co", P1.astype(np.float32).ravel()); me.update()

# ---------- the goon: boots rounded, muscle grooves noted so the game can shade them (the shape stays) ----------
CAV = np.zeros(len(me.vertices))
if GOON:
    def smooth(a, times):                                            # in then out (Taubin): flattens bumps, limbs keep their girth
        for _ in range(times):
            for k in (0.6, -0.62): a = a + k * (np.array([a[nb[i]].mean(0) for i in range(len(a))]) - a)
        return a
    part_w = lambda *ks: np.array([W[:, [i for i, n in enumerate(names) if n.startswith(k)]].sum(1) for k in ks]).sum(0)
    feet = part_w("Foot")
    rounded = P1
    for _ in range(25): rounded = np.array([0.5 * rounded[i] + 0.5 * rounded[nb[i]].mean(0) for i in range(len(rounded))])
    P1 += (rounded - P1) * np.clip(feet * 1.5, 0, 1)[:, None]                                  # boots have no toes
    calm = 1 - np.clip(part_w("Head", "Hand", "Foot"), 0, 1)                                          # face, fingers and boots stay
    me.vertices.foreach_set("co", P1.astype(np.float32).ravel()); me.update()
    N = np.array([v.normal[:] for v in me.vertices])
    cav = ((P1 - smooth(P1, 3)) * N).sum(1) + 0.6 * ((P1 - smooth(P1, 14)) * N).sum(1)              # ridge > 0, groove < 0
    CAV = np.clip(smooth(cav, 1) / np.percentile(np.abs(cav), 92), -1, 1) * calm

# ---------- UVs: keep the model's own layout if it does not overlap, else unwrap; free strip at the right for swatches ----------
def raster(size, W):
    """per texel: position, normal, arm weight, head weight (from the UV triangles)."""
    me.calc_loop_triangles(); uv = me.uv_layers.active.data
    co = np.array([v.co[:] for v in me.vertices]); no = np.array([v.normal[:] for v in me.vertices]); a = W[:, ARM].sum(1); h = W[:, HEAD].sum(1)
    att = np.column_stack([co, no, a, h, CAV]); buf = np.zeros((size, size, 9)); cov = np.zeros((size, size), bool); clash = 0
    for tri in me.loop_triangles:
        q = np.array([uv[l].uv[:] for l in tri.loops]) * size - 0.5; vi = list(tri.vertices)
        x0, y0 = np.floor(q.min(0)).astype(int); x1, y1 = np.ceil(q.max(0)).astype(int)
        x0, y0 = max(x0, 0), max(y0, 0); x1, y1 = min(x1, size - 1), min(y1, size - 1)
        if x1 < x0 or y1 < y0: continue
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        d = (q[1, 1] - q[2, 1]) * (q[0, 0] - q[2, 0]) + (q[2, 0] - q[1, 0]) * (q[0, 1] - q[2, 1])
        if abs(d) < 1e-9: continue
        l0 = ((q[1, 1] - q[2, 1]) * (gx - q[2, 0]) + (q[2, 0] - q[1, 0]) * (gy - q[2, 1])) / d
        l1 = ((q[2, 1] - q[0, 1]) * (gx - q[2, 0]) + (q[0, 0] - q[2, 0]) * (gy - q[2, 1])) / d
        L3 = np.stack([l0, l1, 1 - l0 - l1], -1); ins = L3.min(-1) >= -1e-4
        val = L3 @ att[vi]; yy, xx = gy[ins], gx[ins]; old = cov[yy, xx]
        clash += int((np.linalg.norm(buf[yy, xx, :3] - val[ins][:, :3], axis=-1)[old] > 2.0).sum())
        buf[yy, xx] = val[ins]; cov[yy, xx] = True
    return buf, cov, clash / max(1, cov.sum())
W = weights()
overlap = raster(512, W)[2] if me.uv_layers else 1.0
if overlap > 0.02:
    if not me.uv_layers: me.uv_layers.new()
    bpy.ops.object.select_all(action="DESELECT"); body.select_set(True); bpy.context.view_layer.objects.active = body
    bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT"); bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.008); bpy.ops.object.mode_set(mode="OBJECT")
print(f"model UV overlap {overlap:.1%} -> {'unwrapped again' if overlap > 0.02 else 'kept'}")
for d in me.uv_layers.active.data: d.uv = (d.uv[0] * 0.93, d.uv[1] * 0.93)

# ---------- paint the texture sheet (only when missing or asked, so hand edits survive) ----------
SIZE = 1024
SWATCH = {"webbing": 0.10, "pocket": 0.20}                                   # v position of flat colour swatches at u = 0.97
if REPAINT or not os.path.exists(TEX):
    buf, cov, _ = raster(SIZE, W); q = buf[cov]
    n = q[:, 3:6] / (np.linalg.norm(q[:, 3:6], axis=1, keepdims=True) + 1e-9)
    ids = paint(q[:, :3], n, q[:, 6], q[:, 7])[0]
    img = np.zeros((SIZE, SIZE, 3)); img[cov] = np.array([COL[k] for k in KEYS])[ids] / 255
    filled = cov.copy()
    for _ in range(6):                                                       # bleed past island borders so seams don't show
        for ax, sh in ((0, 1), (0, -1), (1, 1), (1, -1)):
            m = ~filled & np.roll(filled, sh, ax); img[m] = np.roll(img, sh, ax)[m]; filled |= m
    for k, v0 in SWATCH.items():
        y = int(v0 * SIZE); img[y - 30:y + 30, int(0.97 * SIZE) - 20:int(0.97 * SIZE) + 20] = np.array(COL[k]) / 255
    if GOON:                                                                  # ridges and grooves, 0.5 = flat
        cav = np.full((SIZE, SIZE), 0.5); cav[cov] = 0.5 + 0.5 * q[:, 8]
        done = cov.copy()
        for _ in range(6):
            for ax, sh in ((0, 1), (0, -1), (1, 1), (1, -1)):
                m = ~done & np.roll(done, sh, ax); cav[m] = np.roll(cav, sh, ax)[m]; done |= m
        sh_img = bpy.data.images.new("shade", SIZE, SIZE, alpha=True)
        sh_img.pixels.foreach_set(np.dstack([cav, cav, cav, np.ones((SIZE, SIZE))]).astype(np.float32).ravel()); sh_img.filepath_raw = TEX.replace(".png", "_shade.png"); sh_img.file_format = "PNG"; sh_img.save()
        bpy.data.images.remove(sh_img)
    bi = bpy.data.images.new("paint", SIZE, SIZE, alpha=True)
    bi.pixels.foreach_set(np.dstack([img, np.ones((SIZE, SIZE))]).astype(np.float32).ravel()); bi.filepath_raw = TEX; bi.file_format = "PNG"; bi.save()
    bpy.data.images.remove(bi); print("painted", TEX)
else: print("using existing texture", TEX)
tex = bpy.data.images.load(TEX)
mat = bpy.data.materials.new("operator"); mat.use_nodes = True
node = mat.node_tree.nodes.new("ShaderNodeTexImage"); node.image = tex; node.interpolation = "Linear"
bsdf = mat.node_tree.nodes["Principled BSDF"]; bsdf.inputs["Roughness"].default_value = 0.9
mat.node_tree.links.new(node.outputs["Color"], bsdf.inputs["Base Color"]); mat.node_tree.nodes.active = node
me.materials.append(mat)

# ---------- pouches: real geometry, flat swatch colour ----------
bm = bmesh.new(); bm.from_mesh(me); dl = bm.verts.layers.deform.verify(); uvl = bm.loops.layers.uv.active; bm.normal_update()
from mathutils.bvhtree import BVHTree
if not GOON:
    # ---------- the vest as its own layer: a copy of the torso surface, pushed out, with a rim, over the t-shirt ----------
    VEST_BODY, VEST_SHOULDER = 0.22, 0.6                                        # px the vest stands off the shirt: thin, higher on the shoulders
    def vest_out(co): return VEST_BODY + (VEST_SHOULDER - VEST_BODY) * min(max((co.z / H - 0.765) / 0.045, 0.0), 1.0)
    def vest_at(c, v_weights):
        """is this point of the body under the vest? (same outline as the paint)"""
        X, Z = abs(c.x) / H, c.z / H; arm = sum(v_weights.get(i, 0) for i in ARM); headw = sum(v_weights.get(i, 0) for i in HEAD)
        if arm > 0.5 and Z < 0.82: return False
        d_sh = math.hypot(X - 0.112, Z - 0.79)
        return (0.575 <= Z < 0.805 and d_sh > 0.05 and X < 0.15) or (0.805 <= Z < 0.853 and 0.028 < X < 0.075 and headw < 0.6)
    def mix_w(verts):
        w = {}
        for v in verts:
            for k, x in v[dl].items(): w[k] = w.get(k, 0) + x / len(verts)
        return w
    near = [f for f in bm.faces if any(vest_at(v.co, mix_w([v])) for v in f.verts) or vest_at(f.calc_center_median(), mix_w(f.verts))]
    dup = bmesh.ops.duplicate(bm, geom=near)["geom"]
    faces = [g for g in dup if isinstance(g, bmesh.types.BMFace)]
    ret = bmesh.ops.subdivide_edges(bm, edges=list({e for f in faces for e in f.edges}), cuts=3, use_grid_fill=True)
    shell = set(faces) | {g for g in ret["geom"] if isinstance(g, bmesh.types.BMFace)} | {g for g in ret["geom_inner"] if isinstance(g, bmesh.types.BMFace)}
    grew = {f for v in {v for f in shell if f.is_valid for v in f.verts} for f in v.link_faces}
    shell = [f for f in grew if f.is_valid]
    drop = [f for f in shell if not vest_at(f.calc_center_median(), mix_w(f.verts))]
    shell = [f for f in shell if f not in set(drop)]
    bmesh.ops.delete(bm, geom=drop, context="FACES")
    bm.normal_update(); verts = list({v for f in shell for v in f.verts}); normals = {v: v.normal.copy() for v in verts}
    edge_of = lambda v: [e for e in v.link_edges if e.is_boundary]
    for _ in range(8):                                                          # straighten the stair-stepped outline
        new = {v: sum((e.other_vert(v).co for e in edge_of(v)), Vector()) / 2 for v in verts if len(edge_of(v)) == 2}
        for v, co in new.items(): v.co = v.co.lerp(co, 0.6)
    lift = {v: vest_out(v.co) for v in verts}
    for v in verts: v.co += normals[v] * lift[v]
    rim = bmesh.ops.extrude_edge_only(bm, edges=list({e for f in shell for e in f.edges if e.is_boundary}))["geom"]
    back = {}
    for e in [g for g in rim if isinstance(g, bmesh.types.BMEdge)]:
        for v in e.verts:
            if v not in back:
                src = next(o for o in (l.other_vert(v) for l in v.link_edges) if o in normals); back[v] = src
    for v, src in back.items(): v.co = src.co - normals[src] * (lift[src] + 0.1)
    for f in [g for g in rim if isinstance(g, bmesh.types.BMFace)]:
        for l in f.loops: l[uvl].uv = (0.97, SWATCH["webbing"])                  # dark trim round every opening
    bmesh.ops.recalc_face_normals(bm, faces=shell + [g for g in rim if isinstance(g, bmesh.types.BMFace)])
    print("vest layer: faces", len(shell))
    bm.normal_update(); bm.faces.ensure_lookup_table()
    tree = BVHTree.FromBMesh(bm)
    def box(center, size, sw, bone, bevel=0.3):
        ret = bmesh.ops.create_cube(bm, size=1.0); vs = ret["verts"]
        for v in vs: v.co = Vector((v.co.x * size[0], v.co.y * size[1], v.co.z * size[2])) + Vector(center); v[dl][names.index(bone)] = 1.0
        es = list({e for v in vs for e in v.link_edges}); old = set(bm.faces) - {f for v in vs for f in v.link_faces}
        bmesh.ops.bevel(bm, geom=es, offset=bevel, segments=1, affect="EDGES")
        for f in set(bm.faces) - old:
            for l in f.loops: l[uvl].uv = (0.97, SWATCH[sw])
    def surf(x, z, front=True):
        hit = tree.ray_cast(Vector((x, -40 if front else 40, z * H)), Vector((0, 1 if front else -1, 0)))
        return hit[0].y if hit[0] else 0.0
    def plate(x, z, w, h, out_by, bone, front=True, n=6):
        """a pouch / plate that hugs the torso: a grid wrapped onto the surface, standing out_by px proud, weighted like the skin under it."""
        bm.faces.ensure_lookup_table(); o = -1.0 if front else 1.0; mid = surf(x, z, front)
        grid = {}
        for layer, lift in ((0, -0.4), (1, out_by)):
            for a in range(n + 1):
                for b in range(n + 1):
                    px, pz = x + (a / n - 0.5) * w, z + (b / n - 0.5) * h / H
                    hit = tree.ray_cast(Vector((px, 40 * o, pz * H)), Vector((0, -o, 0)))
                    y = hit[0].y if hit[0] and abs(hit[0].y - mid) < 3 else mid
                    edge = layer == 1 and (a in (0, n) or b in (0, n))           # chamfered rim
                    v = bm.verts.new((px, y + o * (lift * 0.4 if edge else lift), pz * H))
                    near = tree.find_nearest(Vector((px, y, pz * H)))[2]
                    for k, val in bm.faces[near].verts[0][dl].items(): v[dl][k] = val
                    grid[layer, a, b] = v
        def face(keys):
            f = bm.faces.new([grid[k] for k in keys])
            for l in f.loops: l[uvl].uv = (0.97, SWATCH["webbing"])
            return f
        faces = []
        for a in range(n):
            for b in range(n):
                for layer in (0, 1): faces.append(face([(layer, a, b), (layer, a + 1, b), (layer, a + 1, b + 1), (layer, a, b + 1)]))
        for a in range(n):
            for c in (0, n): faces.append(face([(0, a, c), (0, a + 1, c), (1, a + 1, c), (1, a, c)])); faces.append(face([(0, c, a), (0, c, a + 1), (1, c, a + 1), (1, c, a)]))
        bmesh.ops.recalc_face_normals(bm, faces=faces)
    for x in (-2.7, 0.0, 2.7): plate(x, 0.628, 2.3, 3.4, 0.45, "Spine")
    plate(-2.4, 0.735, 2.4, 1.9, 0.3, "Chest")
    plate(0, 0.70, 6.0, 5.5, 0.5, "Chest", front=False)
bm.to_mesh(me); bm.free()
for p in me.polygons: p.use_smooth = True; p.material_index = 0
me.set_sharp_from_angle(angle=math.radians(50))
print("verts", len(me.vertices), "faces", len(me.polygons), "unweighted", sum(1 for v in me.vertices if not v.groups))

# ---------- broader shoulders, like the game's frames (done last, so paint and pouches go along) ----------
WIDE = 1.0 if BUILD else 0.0 if GOON else 2.0                                                  # px added to each side (the goons are leaner)
NECK_DROP = 3.5                                                              # px
def widen(v):
    x, z = v.x, v.z / H
    w = 1.0 if (abs(x) > 0.13 * H and z > 0.35) else min(max((z - 0.52) / 0.14, 0.0), 1.0)
    w *= min(max((0.875 - z) / 0.045, 0.0), 1.0)                              # head stays as it is
    v.x += math.copysign(WIDE * min(abs(x) / (0.112 * H), 1.0) * w, x)
    if BUILD:                                                                 # shorter legs, a bigger head
        neck = 0.845 * H
        down = NECK_DROP * min(max((v.z / H - 0.80) / 0.08, 0.0), 1.0)         # the neck gives, the head moves whole
        if v.z > neck: v.x *= 1.08; v.y *= 1.08; v.z = neck + (v.z - neck) * 1.08
        v.z -= down
        v.z -= (1 - 0.86) * min(v.z, 0.50 * H)
for v in me.vertices: widen(v.co)
me.update()
bpy.ops.object.select_all(action="DESELECT"); rig.select_set(True); bpy.context.view_layer.objects.active = rig
bpy.ops.object.mode_set(mode="EDIT")
for b in arm.edit_bones:
    for end in ("head", "tail"):
        v = getattr(b, end).copy(); widen(v); setattr(b, end, v)
bpy.ops.object.mode_set(mode="OBJECT")

# ---------- posing by world direction, renders, save ----------
sc = bpy.context.scene; sc.render.engine = "BLENDER_WORKBENCH"; sc.render.film_transparent = True; sc.render.resolution_x = 500; sc.render.resolution_y = 600
sc.view_settings.view_transform = "Standard"
sc.display.shading.light = "STUDIO"; sc.display.shading.color_type = "TEXTURE"
cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam")); sc.collection.objects.link(cam); sc.camera = cam; cam.data.type = "ORTHO"; cam.data.ortho_scale = 62
def shot(name, loc, rot):
    cam.location = loc; cam.rotation_euler = [math.radians(a) for a in rot]; sc.render.filepath = f"{out}/{name}.png"; bpy.ops.render.render(write_still=True)
FRONT = ((0, -150, 26), (90, 0, 0)); SIDE = ((150, 0, 26), (90, 0, 90)); BACK = ((0, 150, 26), (90, 0, 180)); TOP = ((0, 0, 150), (0, 0, 0))
def aim(bone, d):
    pb = rig.pose.bones[bone]; cur = (pb.tail - pb.head).normalized(); q = cur.rotation_difference(Vector(d).normalized())
    pb.matrix = Matrix.Translation(pb.head) @ q.to_matrix().to_4x4() @ Matrix.Translation(-pb.head) @ pb.matrix
    bpy.context.view_layer.update()
def shrug(q):                                                                 # as the game does it (ragdoll.lua)
    if not GOON: return
    pa = rig.pose.bones[f"UpperArm.{q}"]; arm = (pa.tail - pa.head).normalized(); t = max(0.0, min(1.0, (math.acos(max(-1.0, min(1.0, -arm.z))) - 0.6) / 2.0))
    pb = rig.pose.bones[f"Clavicle.{q}"]; d = (pb.tail - pb.head).normalized()
    keep = [(rig.pose.bones[f"{b}.{q}"], (rig.pose.bones[f"{b}.{q}"].tail - rig.pose.bones[f"{b}.{q}"].head).normalized()) for b in ("UpperArm", "ForeArm", "Hand")]
    aim(f"Clavicle.{q}", d + Vector((0, -0.3 * max(0.0, -arm.y), 0.6 * t * t * (3 - 2 * t))))
    for b, way in keep: aim(b.name, way)                                      # the arm keeps pointing where it did
def reset():
    for pb in rig.pose.bones: pb.matrix_basis = Matrix()
    bpy.context.view_layer.update()
for n, v in (("front", FRONT), ("side", SIDE), ("back", BACK), ("top", TOP)): shot(n, *v)
for q, sx in (("L", 1), ("R", -1)):
    aim(f"UpperArm.{q}", (sx, 0, -0.08)); aim(f"ForeArm.{q}", (sx * 0.12, 0, 1)); aim(f"Hand.{q}", (-sx * 0.35, 0, 1))
for q in "LR": shrug(q)
shot("flex_front", *FRONT); shot("flex_top", *TOP); reset()
for q, sx in (("L", 1), ("R", -1)):                                          # two-handed aim + a step
    aim(f"UpperArm.{q}", (sx * 0.15, -0.8, -0.45)); aim(f"ForeArm.{q}", (-sx * 0.35, -1, 0.05)); aim(f"Hand.{q}", (-sx * 0.3, -1, 0))
aim("UpperLeg.L", (0.12, -0.55, -0.82)); aim("LowerLeg.L", (0.1, -0.05, -1)); aim("UpperLeg.R", (-0.12, 0.3, -0.95)); aim("LowerLeg.R", (-0.1, 0.55, -0.82))
for q in "LR": shrug(q)
shot("aim_side", *SIDE); shot("aim_top", *TOP); shot("aim_front", *FRONT); reset()
for q, sx in (("L", 1), ("R", -1)):                                          # deep crouch, hard elbow bend
    aim(f"UpperLeg.{q}", (sx * 0.25, -0.95, -0.2)); aim(f"LowerLeg.{q}", (0, 0.75, -0.65)); aim(f"Foot.{q}", (sx * 0.1, -1, -0.2))
    aim(f"UpperArm.{q}", (sx * 0.4, -0.3, -0.85)); aim(f"ForeArm.{q}", (-sx * 0.15, -0.35, 0.95))
aim("Spine", (0, -0.45, 0.9)); shot("crouch_side", *SIDE); shot("crouch_front", *FRONT); reset()
for q, sx in (("L", 1), ("R", -1)): aim(f"UpperArm.{q}", (sx * 0.35, 0, 1)); aim(f"ForeArm.{q}", (sx * 0.05, 0, 1)); aim(f"Hand.{q}", (0, 0, 1))
for q in "LR": shrug(q)
shot("overhead_front", *FRONT); reset()
cam.data.ortho_scale = 24
shot("close_front", (0, -150, 39), (90, 0, 0)); shot("close_angle", (-100, -110, 39), (90, 0, -42)); cam.data.ortho_scale = 62
bpy.ops.wm.save_as_mainfile(filepath=f"{out}/operator.blend")
bpy.ops.object.select_all(action="SELECT"); bpy.ops.export_scene.gltf(filepath=f"{out}/operator.glb", use_selection=True)
print("DONE")
