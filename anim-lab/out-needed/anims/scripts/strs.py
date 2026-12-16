"""functions of a game file with the names they touch: python strs.py <file> [file ...]"""
import ljbc, sys, re
z = ljbc.zipped()
def funcs(p, name, out):
    K = lambda d: p["kgc"][len(p["kgc"]) - 1 - d]
    reg = {}; names = []; fns = {}
    for op, a, c, b in p["bc"]:
        n = ljbc.OPS[op]; d = b << 8 | c
        if n in ("TGETS", "TSETS"): names.append(K(c))
        elif n in ("GGET", "GSET", "KSTR"):
            v = K(d)
            if isinstance(v, str): names.append(v)
        if n == "FNEW": reg[a] = K(d)
        elif n == "TSETS" and a in reg: fns[id(reg[a])] = K(c)
    seen = []
    for x in names:
        if isinstance(x, str) and x not in seen: seen.append(x)
    out.append((name, p["params"], seen))
    for i, k in enumerate(p["kgc"]):
        if isinstance(k, dict) and "bc" in k: funcs(k, fns.get(id(k), "?"), out)
    return out
for f in sys.argv[1:]:
    print("=====", f)
    for n, np_, s in funcs(ljbc.parse(z.read(f)), "main", []):
        if n == "main": continue
        print(f"{n}({np_}): {' '.join(s)}")
