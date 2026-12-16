import bpy, sys, math
from mathutils import Vector
glb, out = sys.argv[sys.argv.index("--") + 1:][:2]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=glb)
ms = [o for o in bpy.context.scene.objects if o.type == "MESH"]
o = ms[0]; mw = o.matrix_world.copy(); o.parent = None; o.matrix_world = mw
bpy.context.view_layer.objects.active = o; o.select_set(True); bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
co = [v.co for v in o.data.vertices]
lo = [min(c[i] for c in co) for i in range(3)]; hi = [max(c[i] for c in co) for i in range(3)]
print("MESHES", len(ms), "verts", len(co), "faces", len(o.data.polygons), "bbox", [round(a, 3) for a in lo], [round(a, 3) for a in hi])
H = hi[2] - lo[2]
for k in range(0, 41, 2):
    z = lo[2] + H * k / 40; band = [c for c in co if abs(c.z - z) < H / 60]
    if not band: continue
    xs = sorted(c.x for c in band); ys = [c.y for c in band]
    # clusters in x
    cl = [[xs[0]]]
    for x in xs[1:]:
        if x - cl[-1][-1] > H * 0.04: cl.append([x])
        else: cl[-1].append(x)
    print(f"z/H={k/40:.2f} y[{min(ys)/H:+.3f},{max(ys)/H:+.3f}] x-clusters", [(round(c[0]/H, 3), round(c[-1]/H, 3), len(c)) for c in cl])
sc = bpy.context.scene; sc.render.engine = "BLENDER_WORKBENCH"; sc.render.film_transparent = True; sc.render.resolution_x = 500; sc.render.resolution_y = 600
sc.display.shading.light = "STUDIO"; sc.display.shading.color_type = "SINGLE"; sc.display.shading.single_color = (0.65, 0.68, 0.74)
cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam")); sc.collection.objects.link(cam); sc.camera = cam; cam.data.type = "ORTHO"; cam.data.ortho_scale = H * 1.12
mid = (lo[2] + hi[2]) / 2
for name, loc, rot in (("front", (0, -20, mid), (90, 0, 0)), ("side", (20, 0, mid), (90, 0, 90)), ("top", (0, 0, 30), (0, 0, 0))):
    cam.location = loc; cam.rotation_euler = [math.radians(a) for a in rot]; sc.render.filepath = f"{out}/{name}.png"; bpy.ops.render.render(write_still=True)
