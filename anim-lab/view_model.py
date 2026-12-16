"""Turntable and boot close-ups of a saved operator .blend.  blender -b <operator.blend> -P view_model.py -- <outdir> <tag>"""
import bpy, sys, math
from mathutils import Vector
out, tag = sys.argv[sys.argv.index("--") + 1:]
sc = bpy.context.scene; sc.render.engine = "BLENDER_WORKBENCH"; sc.render.film_transparent = True
sc.display.shading.light = "STUDIO"; sc.display.shading.color_type = "TEXTURE"; sc.view_settings.view_transform = "Standard"
cam = bpy.data.objects["Cam"]; sc.camera = cam
for pb in bpy.data.objects["Rig"].pose.bones: pb.matrix_basis.identity()
def shot(name, target, yaw, pitch, scale, res):
    cam.data.ortho_scale = scale; sc.render.resolution_x, sc.render.resolution_y = res
    d = Vector((math.sin(math.radians(yaw)) * math.cos(math.radians(pitch)), -math.cos(math.radians(yaw)) * math.cos(math.radians(pitch)), math.sin(math.radians(pitch))))
    cam.location = Vector(target) + d * 150; cam.rotation_euler = (-d).to_track_quat("-Z", "Y").to_euler()
    sc.render.filepath = f"{out}/view_{tag}_{name}.png"; bpy.ops.render.render(write_still=True)
for name, yaw in (("front", 0), ("angle", 35), ("side", 90), ("back", 180)): shot(name, (0, 0, 26), yaw, 0, 56, (420, 620))
for name, yaw, pitch in (("boot_front", 0, 8), ("boot_side", 90, 0), ("boot_angle", 40, 25), ("boot_top", 0, 89.9)): shot(name, (0, -0.5, 4), yaw, pitch, 24, (420, 300))
