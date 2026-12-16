"""why does the shoulder look loose in 'down 3': the pose (bone lengths, angles) or the skin (gaps, squeeze)?"""
from lib import *
import steve_gear as R, body as B, muscle as M

def main():
    st = studio(); rows, mat = mesh(st)
    d, P, N = posed(st, rows, mat, 3, np.zeros(len(rows)))
    D = st.st.D
    pts = D.points(st.st.frames[3], st.st.nudges[st.st.frames[3]])
    J = S.JOINTS; rest = D.rest
    print(J)
    for a, b in (("shL", "shR"), ("hipL", "hipR"), ("shL", "elL"), ("shR", "elR"), ("elL", "wrL"), ("elR", "wrR"), ("shL", "hipL"), ("shR", "hipR")):
        if a in J and b in J:
            i, j = J.index(a), J.index(b)
            print(a, b, "posed", round(float(np.linalg.norm(pts[i] - pts[j])), 2), "rest", round(float(np.linalg.norm(rest[i] - rest[j])), 2))
    for i, n in enumerate(J): print(n, pts[i].round(1), st.st.nudges[st.st.frames[3]][i].round(1))
    names = list(B.B)
    m = D.mats
    for n, i in B.B.items():
        if i < len(m):
            sv = np.linalg.svd(m[i][:3, :3], compute_uv=False); print(n, "scale", sv.round(2), "det", round(float(np.linalg.det(m[i][:3, :3])), 2))
    # open edges and squeeze
    first, inv = M.weld(rows); tri = inv.reshape(-1, 3)
    e = np.sort(np.concatenate([tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]]), axis=1); e = e[e[:, 0] != e[:, 1]]
    u, c = np.unique(e, axis=0, return_counts=True); op = u[c == 1]
    mid = rows[first[op], :3].mean(1)
    print("open edges", len(op), "near shoulders", int((np.linalg.norm(np.abs(mid) * [1, 1, 1] - [7.7, .5, 40], axis=1) < 5).sum()))
    skin = (D.mats[D.ubones] * D.uw[..., None, None]).sum(1)
    sv = np.linalg.svd(skin[:, :3, :3], compute_uv=False)
    top = R.dominant(rows.reshape(-1, 3, 17))
    for n in ("Chest", "Clavicle.L", "Clavicle.R", "UpperArm.L", "UpperArm.R"):
        ids = np.unique(D.corner[top == n]); print(n, "min squeeze", sv[ids, -1].min().round(2), "p10", np.percentile(sv[ids, -1], 10).round(2), "max stretch", sv[ids, 0].max().round(2))
    # where corners have split (welded rest corners posed apart)
    pp = P.reshape(-1, 3); c0 = pp[first]; gap = np.linalg.norm(pp - c0[inv], axis=1)
    print("max split between welded corners", gap.max().round(3), int((gap > 0.3).sum()))
    # views
    im = Image.new("RGB", (1200, 620), (40, 40, 46))
    for i, v in enumerate(("top", "front", "back")):
        im.paste(smooth(P, N, mat, np.zeros(len(rows)), v, 398, 600, light=(-0.4, 0.4, 0.82)), (i * 402, 10))
    im.save(HERE / "diag.png")

main()
