"""Retargets many clips in one Blender run, with the existing retargeting of ../../../anim_export.py (its own code is
exec'd, not copied), and writes each as idle.bin / walk.bin are: frames x bones x 4x4 float32, row major.
   blender -b <rig .blend> -P export_jobs.py -- <jobs.json>
   job: {out, pack, action, count, gun?, t0?, t1? (fractions of the clip), mirror?, reverse?}"""
import bpy, sys, math, json, os, pathlib
import numpy as np
from mathutils import Vector, Matrix
jobs = json.load(open(sys.argv[sys.argv.index("--") + 1]))
LAB = pathlib.Path(__file__.replace("\\", "/")).parents[3]
here = str(LAB).replace("\\", "/")
base = open(here + "/pose_export.py").read().split("SIDES =")[0].replace('out = sys.argv[sys.argv.index("--") + 1]', 'out = ""')
exec(base)                                                                            # body, rig, upd, aim, twist, reset
src_text = open(here + "/anim_export.py").read()
retarget = src_text[src_text.index("def P(n)"):src_text.index('GUN = os.environ.get("GUN", "")')]
guns_text = open(here + "/guns.py").read()
packs = {}
def load_pack(path):
    if path in packs: return packs[path]
    objs, acts = set(bpy.data.objects), set(bpy.data.actions)
    bpy.ops.import_scene.gltf(filepath=path)
    arm = next(o for o in bpy.data.objects if o not in objs and o.type == "ARMATURE")
    new = {a.name: a for a in bpy.data.actions if a not in acts}
    packs[path] = (arm, new); return packs[path]
for job in jobs:
    src, acts = load_pack(job["pack"])
    action = job["action"]
    act = acts.get(action) or acts.get(action + "_Armature") or next(a for n, a in sorted(acts.items()) if n.startswith(action))
    src.animation_data_create()
    for t in list(src.animation_data.nla_tracks): src.animation_data.nla_tracks.remove(t)
    src.animation_data.action = act
    if hasattr(src.animation_data, "action_slot") and act.slots: src.animation_data.action_slot = act.slots[0]
    count = job["count"]
    exec(retarget)
    f0, f1 = act.frame_range; t0, t1 = job.get("t0", 0.0), job.get("t1", 1.0)
    loop = action.endswith("_Loop") and t0 == 0.0 and t1 == 1.0
    out_frames = []; gun = job.get("gun", ""); gun_lines = []; yaws = []
    if gun: exec(guns_text)
    for k in range(count):
        u = k / count if loop else (k / (count - 1) if count > 1 else 0.0)
        if job.get("reverse"): u = 1.0 - u
        t = f0 + (f1 - f0) * (t0 + (t1 - t0) * u)
        bpy.context.scene.frame_set(int(t), subframe=t - int(t)); upd(); pose()
        if gun:
            at_, miss = hold(gun)
            d = at_[1] @ Vector((0, 1, 0)); d = Vector((-d.x, -d.y, d.z)).normalized()      # gun space (right, forward, up) -> rig
            h = rig.pose.bones["Hand.R"].head; long_ = GUNS[gun]["support"] is not None
            a_, b_ = h - d * (7 if long_ else 1.5), h + d * (20 if gun in ("m4", "870", "r700") else 14 if long_ else 11)
            gun_lines.append([a_.x, a_.y, b_.x, b_.y])
        S_ = rig.pose.bones["UpperArm.L"].head - rig.pose.bones["UpperArm.R"].head; yaws.append(math.atan2(S_.y, S_.x))
        Wm = rig.matrix_world
        m = np.array([np.array(Wm @ rig.pose.bones[g.name].matrix @ rig.data.bones[g.name].matrix_local.inverted() @ Wm.inverted()) for g in body.vertex_groups])
        if job.get("mirror"):                                                          # left and right swapped, x negated
            names = [g.name for g in body.vertex_groups]
            swap = [names.index(n[:-1] + ("R" if n[-1] == "L" else "L")) if n[-2:] in (".L", ".R") else i for i, n in enumerate(names)]
            F = np.diag([-1.0, 1.0, 1.0, 1.0]); m = np.array([F @ m[swap[i]] @ F for i in range(len(names))])
        out_frames.append(m)
    if job.get("square"):                                      # shoulders straight across, as the game's standing sprites have them
        sign = -1.0 if job.get("mirror") else 1.0; n_ = len(out_frames)
        for k_, m in enumerate(out_frames):
            if job["square"] == "ends":                        # only the first and last pose are squared; the turn in between stays
                u_ = k_ / max(n_ - 1, 1); a_ = -yaws[0] * sign * (1.0 - math.sin(math.pi * u_) ** 0.5 if 0 < u_ < 1 else 1.0)
            else: a_ = -float(np.mean(yaws)) * sign
            Rz = np.eye(4); Rz[:2, :2] = [[math.cos(a_), -math.sin(a_)], [math.sin(a_), math.cos(a_)]]
            out_frames[k_] = np.array([Rz @ b for b in m])
    pathlib.Path(job["out"]).parent.mkdir(parents=True, exist_ok=True)
    np.array(out_frames, np.float32).tofile(job["out"])
    if gun_lines: pathlib.Path(job["out"] + ".gun.json").write_text(json.dumps(gun_lines))
    print("JOB", action, gun, "->", os.path.basename(job["out"]))
