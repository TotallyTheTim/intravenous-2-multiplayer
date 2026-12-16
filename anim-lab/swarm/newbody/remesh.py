import bpy,sys,numpy as np, math
npz,out,pic=sys.argv[sys.argv.index("--")+1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
d=np.load(npz); v=d["v"]; f=d["f"]
me=bpy.data.meshes.new("m"); me.from_pydata(v.tolist(),[],f.tolist()); me.update()
o=bpy.data.objects.new("m",me); sc=bpy.context.scene; sc.collection.objects.link(o)
for p in me.polygons: p.use_smooth=True
# picture of the original, front and back
cam=bpy.data.cameras.new("c"); cam.type="ORTHO"; cam.ortho_scale=4.75; c=bpy.data.objects.new("c",cam); sc.collection.objects.link(c); sc.camera=c
sc.render.engine="BLENDER_WORKBENCH"; sc.render.film_transparent=True; sc.render.resolution_x=760; sc.render.resolution_y=960
sh=sc.display.shading; sh.light="STUDIO"; sh.color_type="SINGLE"; sh.single_color=(0.62,0.55,0.5); sh.show_cavity=True; sh.cavity_type="BOTH"
sc.view_settings.view_transform="Standard"
for name,y,rz in (("front",-10,0),("back",10,math.pi),("side",None,None)):
    if name=="side": c.location=(10,0,2.23); c.rotation_euler=(math.pi/2,0,math.pi/2)
    else: c.location=(0,y,2.23); c.rotation_euler=(math.pi/2,0,rz)
    sc.render.filepath=pic+"_"+name+".png"; bpy.ops.render.render(write_still=True)
bpy.context.view_layer.objects.active=o; o.select_set(True)
m=o.modifiers.new("r","REMESH"); m.mode="VOXEL"; m.voxel_size=0.0095; bpy.ops.object.modifier_apply(modifier="r")
m=o.modifiers.new("s","CORRECTIVE_SMOOTH"); bpy.ops.object.modifier_remove(modifier="s")
me=o.data; me.calc_loop_triangles()
v=np.empty(len(me.vertices)*3);me.vertices.foreach_get("co",v)
f=np.empty(len(me.loop_triangles)*3,int);me.loop_triangles.foreach_get("vertices",f)
np.savez(out,v=v.reshape(-1,3),f=f.reshape(-1,3)); print("REMESH",len(v)//3,len(f)//3)
