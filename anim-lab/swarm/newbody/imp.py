import bpy,sys,numpy as np, mathutils
glb,out=sys.argv[sys.argv.index("--")+1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=glb)
ms=[o for o in bpy.context.scene.objects if o.type=="MESH"]
V=[];F=[];ID=[];n=0;info=[]
for i,o in enumerate(ms):
    me=o.data; M=np.array(o.matrix_world)
    v=np.empty(len(me.vertices)*3);me.vertices.foreach_get("co",v);v=v.reshape(-1,3)
    v=v@M[:3,:3].T+M[:3,3]
    me.calc_loop_triangles()
    f=np.empty(len(me.loop_triangles)*3,int);me.loop_triangles.foreach_get("vertices",f);f=f.reshape(-1,3)
    if np.linalg.det(M[:3,:3])<0: f=f[:,::-1]
    V.append(v);F.append(f+n);ID.append(np.full(len(f),i));n+=len(v)
    info.append((o.name,len(f),v.min(0).round(2).tolist(),v.max(0).round(2).tolist()))
np.savez(out,v=np.concatenate(V),f=np.concatenate(F),id=np.concatenate(ID))
for x in info: print("OBJ",x)
print("TRIS",sum(len(f) for f in F),"VERTS",n)
