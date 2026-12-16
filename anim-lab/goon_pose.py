"""The goon's idle with a pistol, as the game draws it: body bladed, right arm straight out, pistol canted inward, left arm
hanging, breathing.  blender -b out/goon/operator.blend -P goon_pose.py -- <data dir> <preview dir>
Writes goon_idle.bin (frames x bones x 4x4), goon_gun.bin (the pistol, held by the right hand, same layout as model.bin),
and pose.json (frames, where the head is in the 64 px picture)."""
import bpy, bmesh, sys, math, json
import numpy as np
from mathutils import Vector, Matrix
data_dir, preview = sys.argv[sys.argv.index("--") + 1:]
body = bpy.data.objects["Operator"]; rig = bpy.data.objects["Rig"]
here = __file__.replace("\\", "/").rsplit("/", 1)[0]
_argv = sys.argv; sys.argv = ["x", "--", "unused"]
exec(open(here + "/pose_export.py").read().split("SIDES =")[0])        # body, rig, upd, aim, twist, reset
sys.argv = _argv
FRAMES = 13
TURN = 42.0                                  # right shoulder forward, degrees
names = [g.name for g in body.vertex_groups]; HAND = names.index("Hand.R")

def shrug(q, arm):
    """the collarbone follows the arm it is about to hold, as in mod/um_player3d/files/ragdoll.lua."""
    arm = Vector(arm).normalized(); raised = math.acos(max(-1.0, min(1.0, -arm.z))); t = max(0.0, min(1.0, (raised - 0.6) / 2.0))
    lift, reach = 0.6 * t * t * (3 - 2 * t), 0.3 * max(0.0, -arm.y)
    pb = rig.pose.bones[f"Clavicle.{q}"]; d = (pb.tail - pb.head).normalized()
    aim(f"Clavicle.{q}", d + Vector((0, -reach, lift)))
def pose(k):
    b = math.sin(2 * math.pi * k / FRAMES)   # one breath
    reset()
    twist("Hips", 16); twist("Chest", TURN - 16 + 1.5 * b); twist("Head", -TURN)
    shrug("R", (0.14, -1.0, -0.07))
    aim("UpperArm.R", (0.14, -1.0, -0.07 - 0.025 * b)); aim("ForeArm.R", (0.07, -1.0, 0.0 + 0.015 * b)); aim("Hand.R", (0.05, -1.0, 0.0))
    aim("UpperArm.L", (0.36, 0.22 + 0.02 * b, -0.90)); aim("ForeArm.L", (0.12, -0.02, -1.0))
    aim("UpperLeg.L", (0.14, 0.10, -0.98)); aim("LowerLeg.L", (0.12, 0.10, -0.98))
    aim("UpperLeg.R", (-0.14, -0.14, -0.97)); aim("LowerLeg.R", (-0.10, 0.02, -1.0))
def skin_matrices():
    return np.array([np.array(rig.pose.bones[n].matrix @ rig.data.bones[n].matrix_local.inverted()) for n in names])
def head_centre():
    ev = body.evaluated_get(bpy.context.evaluated_depsgraph_get()); me = ev.to_mesh()
    part = [max(v.groups, key=lambda g: g.weight).group for v in body.data.vertices]
    head = np.array([v.co[:] for v, p in zip(me.vertices, part) if p == names.index("Head")]).mean(0)
    ev.to_mesh_clear(); return Vector(head.tolist())

pose(0)
head = head_centre(); hand = rig.pose.bones["Hand.R"].head.lerp(rig.pose.bones["Hand.R"].tail, 0.45)

# the pistol, in posed space: the slide lies flat beside the hand, toward the middle (+x), muzzle forward (-y)
def box(lo, hi):
    (x0, y0, z0), (x1, y1, z1) = lo, hi
    v = [Vector((x, y, z)) for x in (x0, x1) for y in (y0, y1) for z in (z0, z1)]
    faces = ((0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3))
    return [[v[i] for i in f] for f in faces]
muzzle = head.y - 29.5; rear = muzzle + 10.5; cx = hand.x + 3.2; z = hand.z
parts = [("metal", box((cx - 1.0, muzzle, z - 0.3), (cx + 1.0, rear, z + 1.3))),           # slide
         ("dark",  box((cx - 1.6, muzzle + 3.0, z - 0.6), (cx - 1.0, rear, z + 0.6))),     # frame under it, seen from the side it is turned to
         ("dark",  box((hand.x - 0.6, rear - 3.4, z - 0.7), (cx - 1.0, rear - 1.0, z + 0.7)))]   # grip, level, into the hand
SWATCH = {"metal": 0.30, "dark": 0.10}
M = Matrix(skin_matrices()[HAND].tolist()); back = M.inverted()
rows = []
for colour, faces in parts:
    mid = sum((c for f in faces for c in f), Vector()) / (4 * len(faces))
    for f in faces:
        n = (f[1] - f[0]).cross(f[2] - f[0]).normalized()
        if n.dot(sum(f, Vector()) / 4 - mid) < 0: n = -n
        rn = (back.to_3x3() @ n).normalized()
        for i in (0, 1, 2, 0, 2, 3):
            rows.append([*(back @ f[i]), *rn, 0.97, SWATCH[colour], HAND, 0, 0, 0, 1, 0, 0, 0, HAND])
np.array(rows, np.float32).tofile(data_dir + "/goon_gun.bin")

clip = []
for k in range(FRAMES): pose(k); clip.append(skin_matrices())
np.array(clip, np.float32).tofile(data_dir + "/goon_idle.bin")
bones = [rig.data.bones[n] for n in names]                                       # the skeleton at rest, for the ragdoll
json.dump(dict(frames=FRAMES, headX=32 - head.x, headY=32 + head.y, names=names,
               heads=[list(b.head_local) for b in bones], tails=[list(b.tail_local) for b in bones]), open(preview + "/pose.json", "w"))

# a top view at 8x game pixels, to lay beside the game's sprite
pose(0)
for i, (colour, faces) in enumerate(parts):
    me = bpy.data.meshes.new(f"gun{i}"); verts = [c for f in faces for c in f]
    me.from_pydata(verts, [], [[4 * j + q for q in range(4)] for j in range(len(faces))])
    ob = bpy.data.objects.new(me.name, me); bpy.context.scene.collection.objects.link(ob)
    mat = bpy.data.materials.new(me.name); mat.diffuse_color = (0.6, 0.8, 0.75, 1) if colour == "metal" else (0.03, 0.03, 0.05, 1); me.materials.append(mat)
sc = bpy.context.scene; sc.render.engine = "BLENDER_WORKBENCH"; sc.render.film_transparent = True; sc.view_settings.view_transform = "Standard"
sc.render.resolution_x = sc.render.resolution_y = 512
sc.display.shading.light = "STUDIO"; sc.display.shading.color_type = "TEXTURE"
cam = bpy.data.objects.new("Top", bpy.data.cameras.new("Top")); sc.collection.objects.link(cam); sc.camera = cam
cam.data.type = "ORTHO"; cam.data.ortho_scale = 64; cam.location = (0, 0, 150); cam.rotation_euler = (0, 0, math.pi)     # facing up, like the sprites
sc.render.filepath = preview + "/idle_top.png"; bpy.ops.render.render(write_still=True)
print("POSE done", len(rows), "gun corners, head", head[:], "hand", hand[:])
