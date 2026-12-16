"""Mesh of the operator for the in-game renderer.  blender -b out/operator/operator.blend -P export_model.py -- <outdir>
   model.bin: float32 per triangle corner: position 3, normal 3, uv 2, bone 4, weight 4, part 1 (= 17), rest pose as in Blender (faces -y); the game shader turns it round."""
import bpy, sys
import numpy as np
out = sys.argv[sys.argv.index("--") + 1]
body = bpy.data.objects["Operator"]; rig = bpy.data.objects["Rig"]
for pb in rig.pose.bones: pb.matrix_basis.identity()
bpy.context.view_layer.update()
me = body.data; me.calc_loop_triangles(); M = np.array(body.matrix_world)
assert np.allclose(M, np.eye(4), atol=1e-5), "body object is transformed: " + str(M)
weights = []
for v in me.vertices:
    g = sorted(((x.weight, x.group) for x in v.groups), reverse=True)[:4]; s = sum(w for w, _ in g); g += [(0.0, 0)] * (4 - len(g))
    weights.append(([b for _, b in g], [w / s for w, _ in g]))
part = [max(v.groups, key=lambda g: g.weight).group for v in me.vertices]
uv = me.uv_layers.active.data; rows = []
for t in me.loop_triangles:
    for corner, li in zip(t.vertices, t.loops):
        rows.append([*me.vertices[corner].co, *me.vertices[corner].normal, *uv[li].uv, *weights[corner][0], *weights[corner][1], part[t.vertices[0]]])
np.array(rows, np.float32).tofile(out + "/model.bin")
print("MODEL", len(rows), "corners,", len(body.vertex_groups), "bones")
