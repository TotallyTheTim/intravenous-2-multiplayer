"""Rest skeleton of both rigs -> ../work/skel_<rig>.json {names, parents, heads, tails} (bone order = the clip files)."""
import sys, json, pathlib
import bpy
out = pathlib.Path(sys.argv[sys.argv.index("--") + 1])
rig = next(o for o in bpy.data.objects if o.type == "ARMATURE")
goon = json.loads(sys.argv[sys.argv.index("--") + 2])
B = [rig.data.bones[n] for n in goon if n in rig.data.bones]
names = [b.name for b in B]
def up(b):
    p = b.parent
    while p and p.name not in names: p = p.parent
    return names.index(p.name) if p else -1
data = dict(names=names, parents=[up(b) for b in B], heads=[list(rig.matrix_world @ b.head_local) for b in B],
            tails=[list(rig.matrix_world @ b.tail_local) for b in B])
out.write_text(json.dumps(data)); print("JOB", len(names))
