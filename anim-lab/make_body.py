"""Steve: ONE skinned mesh + humanoid armature (realistic proportions, 51 px tall, muscular but human).
   blender -b -P make_body.py -- <abs out dir>
   Units: sprite pixels. Z up, character faces +Y, left = +X. Outputs steve.blend, steve.glb, front/side/top/pose PNGs."""
import bpy, bmesh, sys, math
from mathutils import Vector
out = sys.argv[sys.argv.index("--") + 1]
bpy.ops.wm.read_factory_settings(use_empty=True)

# ---------- skeleton (anthropometric: H = 51, thigh/shin ~ .245H, upper arm .186H, forearm .146H, hand .108H) ----------
J = {}
def L(n, p): J[n + ".L"] = Vector(p); J[n + ".R"] = Vector((-p[0], p[1], p[2]))
J["pelvis"] = Vector((0, 0, 27)); J["spine"] = Vector((0, 0, 31)); J["chest"] = Vector((0, 0, 37)); J["neckbase"] = Vector((0, 0, 43)); J["neck"] = Vector((0, 0, 45.6)); J["headtop"] = Vector((0, 0.2, 51))
L("shoulder", (7.8, 0, 42.4)); L("elbow", (11.1, 0, 33.5)); L("wrist", (12.7, 0, 26.3)); L("fingers", (13.7, 0, 20.9))
L("hip", (4.2, 0, 27)); L("knee", (4.5, 0.2, 14.5)); L("ankle", (4.6, 0, 2.6)); L("toe", (4.6, 5.8, 1.0))
BONES = [("Hips", None, "pelvis", "spine"), ("Spine", "Hips", "spine", "chest"), ("Chest", "Spine", "chest", "neckbase"), ("Neck", "Chest", "neckbase", "neck"), ("Head", "Neck", "neck", "headtop")]
for s in "LR":
    BONES += [(f"Clavicle.{s}", "Chest", "neckbase", f"shoulder.{s}"), (f"UpperArm.{s}", f"Clavicle.{s}", f"shoulder.{s}", f"elbow.{s}"), (f"ForeArm.{s}", f"UpperArm.{s}", f"elbow.{s}", f"wrist.{s}"),
              (f"Hand.{s}", f"ForeArm.{s}", f"wrist.{s}", f"fingers.{s}"), (f"UpperLeg.{s}", "Hips", f"hip.{s}", f"knee.{s}"), (f"LowerLeg.{s}", f"UpperLeg.{s}", f"knee.{s}", f"ankle.{s}"), (f"Foot.{s}", f"LowerLeg.{s}", f"ankle.{s}", f"toe.{s}")]

# ---------- skin graph: vertex positions + (rx, ry) radii give the muscular-but-human volume ----------
V = {}  # name -> (pos, rx, ry)
def sv(n, p, rx, ry): V[n] = (Vector(p), rx, ry)
sv("pelvis", (0, 0, 28), 5.2, 4.2); sv("waist", (0, 0, 34), 4.8, 3.8); sv("chest", (0, 0, 39.5), 6.9, 4.8); sv("traps", (0, 0, 43), 6.4, 3.8)
sv("neck", (0, 0, 44.9), 2.3, 2.3); sv("jaw", (0, 0.4, 46.6), 2.9, 3.2); sv("head", (0, 0.3, 48.1), 3.3, 3.7); sv("crown", (0, 0.2, 49.6), 2.3, 2.7)
E = [("pelvis", "waist"), ("waist", "chest"), ("chest", "traps"), ("traps", "neck"), ("neck", "jaw"), ("jaw", "head"), ("head", "crown")]
for s, sx in (("L", 1), ("R", -1)):
    sv(f"sh{s}", (7.8 * sx, 0, 42.2), 3.6, 3.6); sv(f"bi{s}", (9.5 * sx, 0, 37.9), 3.1, 3.1); sv(f"el{s}", (11.1 * sx, 0, 33.5), 2.45, 2.45)
    sv(f"fa{s}", (11.9 * sx, 0, 29.9), 2.5, 2.4); sv(f"wr{s}", (12.7 * sx, 0, 26.3), 1.6, 1.3); sv(f"ha{s}", (13.2 * sx, 0, 23.7), 2.0, 1.1); sv(f"ti{s}", (13.7 * sx, 0, 21.2), 1.4, 0.9)
    sv(f"hp{s}", (4.2 * sx, 0, 27), 4.0, 4.1); sv(f"th{s}", (4.4 * sx, 0, 21), 3.7, 3.9); sv(f"kn{s}", (4.5 * sx, 0.2, 14.5), 2.7, 2.8)
    sv(f"ca{s}", (4.55 * sx, -0.3, 9.5), 2.8, 2.7); sv(f"an{s}", (4.6 * sx, 0, 2.8), 1.8, 1.8); sv(f"fo{s}", (4.6 * sx, 2.5, 1.6), 2.0, 1.4); sv(f"to{s}", (4.6 * sx, 5.6, 1.1), 1.9, 1.1)
    E += [("traps", f"sh{s}"), (f"sh{s}", f"bi{s}"), (f"bi{s}", f"el{s}"), (f"el{s}", f"fa{s}"), (f"fa{s}", f"wr{s}"), (f"wr{s}", f"ha{s}"), (f"ha{s}", f"ti{s}"),
          ("pelvis", f"hp{s}"), (f"hp{s}", f"th{s}"), (f"th{s}", f"kn{s}"), (f"kn{s}", f"ca{s}"), (f"ca{s}", f"an{s}"), (f"an{s}", f"fo{s}"), (f"fo{s}", f"to{s}")]
RM = float(sys.argv[sys.argv.index('--') + 2]) if len(sys.argv) > sys.argv.index('--') + 2 else 1.0
bm = bmesh.new(); sk = bm.verts.layers.skin.verify(); idx = {}
for n, (p, rx, ry) in V.items():
    v = bm.verts.new(p); v[sk].radius = (rx * RM, ry * RM); idx[n] = v
idx["pelvis"][sk].use_root = True
bm.verts.ensure_lookup_table()
for a, b in E: bm.edges.new((idx[a], idx[b]))
me = bpy.data.meshes.new("SteveMesh"); bm.to_mesh(me); bm.free()
body = bpy.data.objects.new("Steve", me); bpy.context.scene.collection.objects.link(body)
sm = body.modifiers.new("Skin", "SKIN"); sm.branch_smoothing = 0.7; sm.use_smooth_shade = True
sub = body.modifiers.new("Subsurf", "SUBSURF"); sub.levels = 2; sub.render_levels = 2
bpy.context.view_layer.objects.active = body; body.select_set(True)
bpy.ops.object.modifier_apply(modifier="Skin"); bpy.ops.object.modifier_apply(modifier="Subsurf")
for p in me.polygons: p.use_smooth = True

# ---------- armature + automatic weights ----------
arm = bpy.data.armatures.new("SteveRig"); rig = bpy.data.objects.new("SteveRig", arm); bpy.context.scene.collection.objects.link(rig)
bpy.context.view_layer.objects.active = rig; bpy.ops.object.mode_set(mode="EDIT")
for n, par, h, t in BONES:
    b = arm.edit_bones.new(n); b.head = J[h]; b.tail = J[t]
    if n.startswith("Foot"): b.roll = 0
for n, par, h, t in BONES:
    if par: arm.edit_bones[n].parent = arm.edit_bones[par]
bpy.ops.object.mode_set(mode="OBJECT")
bpy.ops.object.select_all(action="DESELECT"); body.select_set(True); rig.select_set(True); bpy.context.view_layer.objects.active = rig
bpy.ops.object.parent_set(type="ARMATURE_AUTO")
vg = len(body.vertex_groups); unweighted = sum(1 for v in me.vertices if not v.groups)
print(f"MESH verts={len(me.vertices)} faces={len(me.polygons)} bones={len(BONES)} vertex_groups={vg} unweighted_verts={unweighted}")
zs = [v.co.z for v in me.vertices]; xs = [v.co.x for v in me.vertices]; ys = [v.co.y for v in me.vertices]
print(f"BBOX height {min(zs):.1f}..{max(zs):.1f}  width {min(xs):.1f}..{max(xs):.1f}  depth {min(ys):.1f}..{max(ys):.1f}")

def width(z0, lo=-99, hi=99, tol=0.5):
    xs = [v.co.x for v in me.vertices if abs(v.co.z - z0) < tol and lo <= v.co.x <= hi]; ys = [v.co.y for v in me.vertices if abs(v.co.z - z0) < tol and lo <= v.co.x <= hi]
    return (round(max(xs) - min(xs), 1), round(max(ys) - min(ys), 1)) if xs else None
print("WIDTH(x,y) chest39.5", width(39.5), "waist34", width(34), "head47.9", width(47.9), "neck45.2", width(45.2), "thigh21 L", width(21, 0, 99), "calf9.5 L", width(9.5, 0, 99), "elbow35.2 L-arm", width(35.2, 8, 99), "bicep39 arm", width(39.0, 8, 99))
# ---------- preview renders ----------
sc = bpy.context.scene; sc.render.engine = "BLENDER_WORKBENCH"; sc.render.film_transparent = True; sc.render.resolution_x = 480; sc.render.resolution_y = 600
sh = sc.display.shading; sh.light = "STUDIO"; sh.color_type = "SINGLE"; sh.single_color = (0.62, 0.66, 0.74); sh.show_cavity = False
cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam")); sc.collection.objects.link(cam); sc.camera = cam; cam.data.type = "ORTHO"; cam.data.ortho_scale = 62
def shot(name, loc, rot):
    cam.location = loc; cam.rotation_euler = [math.radians(a) for a in rot]; sc.render.filepath = f"{out}/{name}.png"; bpy.ops.render.render(write_still=True)
def views(tag):
    shot(tag + "front", (0, 120, 25.5), (90, 0, 180)); shot(tag + "side", (120, 0, 25.5), (90, 0, 90)); shot(tag + "top", (0, 0, 120), (0, 0, 0))
views("")
# pose test: bones really move the mesh (arms raised and elbows bent, one leg stepping)
bpy.context.view_layer.objects.active = rig; bpy.ops.object.mode_set(mode="POSE")
def rot(name, x=0, y=0, z=0): pb = rig.pose.bones[name]; pb.rotation_mode = "XYZ"; pb.rotation_euler = [math.radians(x), math.radians(y), math.radians(z)]
rot("UpperArm.L", z=-55); rot("UpperArm.R", z=55); rot("ForeArm.L", z=-70); rot("ForeArm.R", z=70); rot("UpperLeg.L", x=-35); rot("LowerLeg.L", x=40); rot("Spine", x=8)
bpy.context.view_layer.update(); views("pose_")
bpy.ops.object.mode_set(mode="OBJECT")
for pb in rig.pose.bones: pb.rotation_euler = (0, 0, 0)
bpy.ops.wm.save_as_mainfile(filepath=f"{out}/steve.blend")
bpy.ops.object.select_all(action="SELECT"); bpy.ops.export_scene.gltf(filepath=f"{out}/steve.glb", use_selection=True, export_apply=False)
print("DONE")
