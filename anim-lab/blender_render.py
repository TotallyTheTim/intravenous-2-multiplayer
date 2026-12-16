"""Headless Blender: render each exported frame top-down (orthographic) to out/blender/png/frame_<id>.png.
   blender -b -P blender_render.py -- <frames.json> <out_dir> [px_per_unit] [only_id ...]"""
import bpy, sys, json, math, pathlib
from mathutils import Matrix, Vector

argv = sys.argv[sys.argv.index("--") + 1:]
data = json.loads(pathlib.Path(argv[0]).read_text()); outdir = pathlib.Path(argv[1]).resolve(); outdir.mkdir(parents=True, exist_ok=True)
ppu = int(argv[2]) if len(argv) > 2 else 8
only = {int(a) for a in argv[3:]}
S = data["canvas"]

bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
sc.render.engine = "BLENDER_WORKBENCH"
sc.render.resolution_x = sc.render.resolution_y = S * ppu
sc.render.film_transparent = True
sc.render.image_settings.file_format = "PNG"; sc.render.image_settings.color_mode = "RGBA"
sh = sc.display.shading
sh.light = "STUDIO"; sh.color_type = "OBJECT"; sh.show_shadows = False; sh.show_cavity = False
sh.studio_light = "Default" if "Default" in [l.name for l in bpy.context.preferences.studio_lights] else sh.studio_light
sc.view_settings.view_transform = "Standard"

cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam")); sc.collection.objects.link(cam); sc.camera = cam
cam.data.type = "ORTHO"; cam.data.ortho_scale = S; cam.location = (0, 0, 200); cam.rotation_euler = (0, 0, 0)
cam.data.clip_start = 1; cam.data.clip_end = 400

bpy.ops.mesh.primitive_uv_sphere_add(radius=1, segments=32, ring_count=20)
base = bpy.context.active_object; base.data.name = "unit_sphere"
for p in base.data.polygons: p.use_smooth = True
mesh = base.data; bpy.data.objects.remove(base)

for fr in data["frames"]:
    if only and fr["id"] not in only: continue
    objs = []
    for part in fr["parts"]:
        o = bpy.data.objects.new("p", mesh)
        M = Matrix([[*part["m"][0], part["c"][0]], [*part["m"][1], part["c"][1]], [*part["m"][2], part["c"][2]], [0, 0, 0, 1]])
        o.matrix_world = M
        c = data["colors"][part["part"]]; o.color = (c[0] / 255, c[1] / 255, c[2] / 255, 1)
        sc.collection.objects.link(o); objs.append(o)
    sc.render.filepath = str(outdir / f"frame_{fr['id']:03d}.png")
    bpy.ops.render.render(write_still=True)
    for o in objs: bpy.data.objects.remove(o)
print("RENDERED", len(data["frames"]) if not only else len(only))
