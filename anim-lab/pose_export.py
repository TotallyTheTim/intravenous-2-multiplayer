"""Pose the operator rig and export each posed mesh. blender -b <operator.blend> -P pose_export.py -- <out.npz>"""
import bpy, sys, math
import numpy as np
from mathutils import Vector, Matrix
out = sys.argv[sys.argv.index("--") + 1]
body = bpy.data.objects["Operator"]; rig = bpy.data.objects["Rig"]
def upd(): bpy.context.view_layer.update()
def aim(bone, d):
    pb = rig.pose.bones[bone]; q = (pb.tail - pb.head).normalized().rotation_difference(Vector(d).normalized())
    pb.matrix = Matrix.Translation(pb.head) @ q.to_matrix().to_4x4() @ Matrix.Translation(-pb.head) @ pb.matrix; upd()
def twist(bone, deg):
    pb = rig.pose.bones[bone]
    pb.matrix = Matrix.Translation(pb.head) @ Matrix.Rotation(math.radians(deg), 4, "Z") @ Matrix.Translation(-pb.head) @ pb.matrix; upd()
def reset():
    for pb in rig.pose.bones: pb.matrix_basis = Matrix()
    upd()
SIDES = (("L", 1), ("R", -1))
def arms(swing):                      # swing > 0: left arm forward, right arm back
    for q, s in SIDES:
        f = swing * s
        aim(f"UpperArm.{q}", (s * 0.40, -0.16 * f, -0.9)); aim(f"ForeArm.{q}", (s * 0.16, -0.22 - 0.16 * max(f, 0) + 0.08 * max(-f, 0), -0.9))
def legs(swing):                      # swing > 0: right leg forward
    for q, s in SIDES:
        f = -swing * s
        aim(f"UpperLeg.{q}", (s * 0.13, -0.55 * f, -0.95)); aim(f"LowerLeg.{q}", (s * 0.12, -0.55 * f + 0.45 * abs(min(f, 0)) + 0.1, -0.95))
def idle(): arms(0); legs(0)
def walk(sw):
    twist("Chest", -26 * sw); twist("Head", 22 * sw); arms(sw); legs(sw)
def pistol(tw):
    twist("Chest", tw); twist("Head", -tw * 0.8)
    for q, s in SIDES:
        aim(f"UpperArm.{q}", (s * 0.22, -0.82, -0.5)); aim(f"ForeArm.{q}", (-s * 0.50, -0.86, 0.12)); aim(f"Hand.{q}", (-s * 0.3, -1, 0))
    legs(0.3)
POSES = {"idle": (idle, False), "walk_a": (lambda: walk(1.0), False), "walk_mid": (lambda: walk(0.0), False), "walk_b": (lambda: walk(-1.0), False),
         "pistol": (lambda: pistol(-14), True), "pistol_b": (lambda: pistol(-22), True)}
data = {}
for name, (fn, gun) in POSES.items():
    reset(); fn()
    ev = body.evaluated_get(bpy.context.evaluated_depsgraph_get()); me = ev.to_mesh(); me.calc_loop_triangles()
    co = np.array([v.co[:] for v in me.vertices]); no = np.array([v.normal[:] for v in me.vertices]); uv = me.uv_layers.active.data
    tris = np.array([list(t.vertices) for t in me.loop_triangles]); tuv = np.array([[uv[l].uv[:] for l in t.loops] for t in me.loop_triangles])
    g = None
    if gun: g = np.array((rig.pose.bones["Hand.L"].tail + rig.pose.bones["Hand.R"].tail) / 2)
    for a in (co, no): a[:, :2] *= -1                                # face +Y = "up" in the sprite, like the game's frames
    legs_i = [g.index for g in body.vertex_groups if g.name.split(".")[0] in ("UpperLeg", "LowerLeg", "Foot")]   # legs are their own sprite layer in the game
    data[name + "|leg"] = np.array([sum(g.weight for g in v.groups if g.group in legs_i) > 0.5 for v in body.data.vertices])
    data[name + "|part"] = np.array([max(v.groups, key=lambda g: g.weight).group for v in body.data.vertices])   # dominant bone, for form lines
    W = np.zeros((len(body.data.vertices), len(body.vertex_groups)))
    for v in body.data.vertices:
        for vg in v.groups: W[v.index, vg.group] = vg.weight
    gi = {g.name: g.index for g in body.vertex_groups}; flip = np.array([-1.0, -1.0, 1.0])
    for q in "LR":                                                       # arm weights and joints, so arms can be re-posed outside Blender
        data[f"{name}|wU{q}"] = W[:, gi[f"UpperArm.{q}"]]; data[f"{name}|wF{q}"] = W[:, gi[f"ForeArm.{q}"]] + W[:, gi[f"Hand.{q}"]]
        data[f"{name}|S{q}"] = np.array(rig.pose.bones[f"UpperArm.{q}"].head) * flip; data[f"{name}|E{q}"] = np.array(rig.pose.bones[f"ForeArm.{q}"].head) * flip
        data[f"{name}|H{q}"] = np.array(rig.pose.bones[f"Hand.{q}"].tail) * flip
    data[name + "|co"] = co; data[name + "|no"] = no; data[name + "|tri"] = tris; data[name + "|uv"] = tuv
    if gun: g[:2] *= -1; data[name + "|gun"] = g
    ev.to_mesh_clear()
np.savez(out, **data); print("EXPORTED", list(POSES))
