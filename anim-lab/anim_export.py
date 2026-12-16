"""Put an animation from a Quaternius pack (CC0) on the operator rig and export each frame like pose_export.py does.
   blender -b out/operator/operator.blend -P anim_export.py -- <pack.glb> <action> <frames> <out.npz>
   Retarget: each of our bones is aimed along the pack skeleton's joint-to-joint direction, plus hip and shoulder yaw."""
import bpy, sys, math
import numpy as np
from mathutils import Vector, Matrix
glb, action, count, out = sys.argv[sys.argv.index("--") + 1:]; count = int(count)
here = __file__.replace("\\", "/").rsplit("/", 1)[0]
_argv = sys.argv; sys.argv = ["x", "--", out]
exec(open(here + "/pose_export.py").read().split("SIDES =")[0])        # body, rig, aim, twist, reset
sys.argv = _argv
mine = set(bpy.data.objects); bpy.ops.import_scene.gltf(filepath=glb)
src = next(o for o in bpy.data.objects if o not in mine and o.type == "ARMATURE")
act = next(a for a in bpy.data.actions if a.name == action or a.name.startswith(action))
src.animation_data_create()
for t in list(src.animation_data.nla_tracks): src.animation_data.nla_tracks.remove(t)
src.animation_data.action = act
if hasattr(src.animation_data, "action_slot") and act.slots: src.animation_data.action_slot = act.slots[0]
def P(n): return src.matrix_world @ src.pose.bones[n].head
def R(n): return src.matrix_world @ src.data.bones[n].head_local
def yaw(v): return math.atan2(v.y, v.x)
def head(n): return rig.pose.bones[n].head.copy()
def wrap(a): return (a + math.pi) % (2 * math.pi) - math.pi
print("source left is +x:", R("upperarm_l").x > 0, "| source faces -y:", (R("ball_l") - R("foot_l")).y < 0, "| frames", tuple(act.frame_range))
CHAIN = [("UpperArm", "upperarm", "lowerarm"), ("ForeArm", "lowerarm", "hand"), ("Hand", "hand", "middle_01"),
         ("UpperLeg", "thigh", "calf"), ("LowerLeg", "calf", "foot"), ("Foot", "foot", "ball")]
import os
STRIDES = dict(Walk_Loop="0.5", Jog_Fwd_Loop="0.3", Sprint_Loop="0.45", ClimbUp_1m="0.3")   # leg stride, chosen by the user
RUN = action in ("Sprint_Loop", "Jog_Fwd_Loop")            # runs: arms close to the body (chosen by the user with the sliders)
TWIST = float(os.environ.get("TWIST", "0"))        # extra shoulder turn in degrees at full arm swing (the game turns its whole upper body)
TUCK = float(os.environ.get("TUCK", "0.8" if RUN else "1.0"))        # how much of the arms' forward / back reach is kept
SPREAD = float(os.environ.get("SPREAD", "0.3" if RUN else "1.0"))      # how far the arms stick out sideways: 1 as the pack has it, 0 straight along the body
STRIDE = float(os.environ.get("STRIDE", STRIDES.get(action, "1.0")))      # how far the legs reach forward and back: 1 as the pack has it
def swing_at(): return P("hand_l").y - P("hand_r").y
def frame_at(t): bpy.context.scene.frame_set(int(t), subframe=t - int(t))
_f0, _f1 = act.frame_range; _s = []
for k in range(count): frame_at(_f0 + (_f1 - _f0) * k / count); _s.append(swing_at())
MID, AMP = (max(_s) + min(_s)) / 2, (max(_s) - min(_s)) / 2 or 1.0
FULL = not action.endswith("_Loop")
def pose():
    reset()
    twist("Hips", math.degrees(wrap(yaw(P("thigh_l") - P("thigh_r")) - yaw(R("thigh_l") - R("thigh_r")))))
    if FULL:                                        # climbs, rolls, falls: the whole body leans and travels
        aim("Hips", P("spine_01") - P("pelvis"))
        move = (P("pelvis") - R("pelvis")) * (rig.data.bones["Hips"].head_local.z / R("pelvis").z)
        pb = rig.pose.bones["Hips"]; pb.matrix = Matrix.Translation(move) @ pb.matrix; upd()
    aim("Spine", P("spine_02") - P("spine_01")); aim("Chest", P("neck_01") - P("spine_02"))
    want = wrap(yaw(P("upperarm_l") - P("upperarm_r")) - yaw(R("upperarm_l") - R("upperarm_r")))
    want += math.radians(TWIST) * (swing_at() - MID) / AMP
    have = wrap(yaw(head("UpperArm.L") - head("UpperArm.R")))
    twist("Chest", math.degrees(wrap(want - have)))
    aim("Neck", P("Head") - P("neck_01")); twist("Head", -math.degrees(want) * 0.8)
    for q, s in (("L", "l"), ("R", "r")):
        for ours, a, b in CHAIN:
            d = P(f"{b}_{s}") - P(f"{a}_{s}")
            if ours in ("UpperArm", "ForeArm", "Hand"): d.y *= TUCK; d.x *= SPREAD
            else: d.y *= STRIDE
            aim(f"{ours}.{q}", d)

HEADFWD = float(os.environ.get("HEADFWD", "0"))
HEADUP = float(os.environ.get("HEADUP", "0"))        # tip the head back so the mask's opening shows from above
_pose = pose
def pose():
    _pose()
    pb = rig.pose.bones["Head"]
    pb.matrix = Matrix.Translation(pb.head) @ Matrix.Rotation(math.radians(-HEADUP), 4, "X") @ Matrix.Translation(-pb.head) @ pb.matrix; upd()
    pb.matrix = Matrix.Translation((0, -HEADFWD, 0.6 if HEADFWD else 0.0)) @ pb.matrix; upd()            # forward and a touch up, clear of the shoulders

GUN = os.environ.get("GUN", "")
if GUN: exec(open(here + "/guns.py").read())
data = {}; f0, f1 = act.frame_range
groups = body.vertex_groups; gi = {g.name: g.index for g in groups}
legs_i = [g.index for g in groups if g.name.split(".")[0] in ("UpperLeg", "LowerLeg", "Foot")]
flip = np.array([-1.0, -1.0, 1.0])
for k in range(count):
    t = f0 + (f1 - f0) * k / count; bpy.context.scene.frame_set(int(t), subframe=t - int(t)); upd(); pose()
    if GUN:
        at_, miss = hold(GUN)
        if max(miss.values()) > 0.5: print("REACH", GUN, "frame", k, "short by", {q: round(v, 1) for q, v in miss.items()})
    Wm = rig.matrix_world
    bones_now = np.array([np.array(Wm @ rig.pose.bones[g.name].matrix @ rig.data.bones[g.name].matrix_local.inverted() @ Wm.inverted()) for g in body.vertex_groups])
    ev = body.evaluated_get(bpy.context.evaluated_depsgraph_get()); me = ev.to_mesh(); me.calc_loop_triangles()
    co = np.array([v.co[:] for v in me.vertices]) * flip; no = np.array([v.normal[:] for v in me.vertices]) * flip; uv = me.uv_layers.active.data
    n = f"f{k:02d}"
    data[n + "|bones"] = bones_now
    data[n + "|co"] = co; data[n + "|no"] = no
    data[n + "|tri"] = np.array([list(t_.vertices) for t_ in me.loop_triangles]); data[n + "|uv"] = np.array([[uv[l].uv[:] for l in t_.loops] for t_ in me.loop_triangles])
    W = np.zeros((len(body.data.vertices), len(groups)))
    for v in body.data.vertices:
        for vg in v.groups: W[v.index, vg.group] = vg.weight
    data[n + "|leg"] = W[:, legs_i].sum(1) > 0.5; data[n + "|part"] = W.argmax(1)
    for q in "LR":
        data[f"{n}|wU{q}"] = W[:, gi[f"UpperArm.{q}"]]; data[f"{n}|wF{q}"] = W[:, gi[f"ForeArm.{q}"]] + W[:, gi[f"Hand.{q}"]]
        data[f"{n}|S{q}"] = np.array(rig.pose.bones[f"UpperArm.{q}"].head) * flip; data[f"{n}|E{q}"] = np.array(rig.pose.bones[f"ForeArm.{q}"].head) * flip
        data[f"{n}|H{q}"] = np.array(rig.pose.bones[f"Hand.{q}"].tail) * flip
    ev.to_mesh_clear()
    if GUN: data[n + "|gunat"] = np.array(at_[0][:]) * flip; data[n + "|gunrot"] = np.array(at_[1]); data[n + "|gunpivot"] = np.array(at_[2][:])
if GUN: data["meta|gun"] = np.array(GUN)
data["meta|legparts"] = np.array(legs_i); data["meta|headparts"] = np.array([gi["Head"], gi["Neck"]]); data["meta|frames"] = np.array(count); data["meta|seconds"] = np.array((f1 - f0) / bpy.context.scene.render.fps)
np.savez(out, **data); print("EXPORTED", count, "frames,", round(float(data["meta|seconds"]), 2), "s")
