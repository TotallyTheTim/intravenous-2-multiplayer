import bpy,sys,numpy as np
npz,out,target=sys.argv[sys.argv.index("--")+1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
d=np.load(npz)
me=bpy.data.meshes.new("m"); me.from_pydata(d["v"].tolist(),[],d["f"].tolist()); me.update()
o=bpy.data.objects.new("m",me); bpy.context.scene.collection.objects.link(o)
bpy.context.view_layer.objects.active=o; o.select_set(True)
# drop loose islands left inside the blockout, then collapse
import bmesh
bm=bmesh.new(); bm.from_mesh(me); seen=set(); isl=[]
for v in bm.verts:
    if v in seen: continue
    st=[v]; seen.add(v); part=[]
    while st:
        x=st.pop(); part.append(x)
        for e in x.link_edges:
            y=e.other_vert(x)
            if y not in seen: seen.add(y); st.append(y)
    isl.append(part)
isl.sort(key=len,reverse=True); print("ISLANDS",[len(p) for p in isl[:8]],len(isl))
bmesh.ops.delete(bm,geom=[v for p in isl if len(p)<600 for v in p],context="VERTS")
bm.to_mesh(me); bm.free(); me.update(); me.calc_loop_triangles()
m=o.modifiers.new("d","DECIMATE"); m.ratio=float(target)/len(me.loop_triangles); m.use_collapse_triangulate=True
bpy.ops.object.modifier_apply(modifier="d"); me=o.data; me.calc_loop_triangles()
v=np.array([x.co for x in me.vertices]); n=np.array([x.normal for x in me.vertices])
f=np.array([t.vertices for t in me.loop_triangles])
np.savez(out,v=v,f=f,n=n); print("DEC",len(v),len(f))
