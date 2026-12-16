import ljbc, sys
def dis(p, name="main"):
    K = lambda d: p["kgc"][len(p["kgc"]) - 1 - d]
    print("--", name, "params", p["params"])
    for i,(op,a,c,b) in enumerate(p["bc"]):
        n = ljbc.OPS[op]; d = b<<8|c; x = ""
        if n in ("KSTR","GGET","GSET"): x = repr(K(d))
        elif n in ("TGETS","TSETS"): x = repr(K(c))
        elif n=="KNUM": x = p["kn"][d]
        elif n=="KSHORT": x = d-65536 if d>=32768 else d
        elif n in ("TDUP",): x = K(d)
        elif n.endswith("VN") or n.endswith("NV"): x = p["kn"][c]
        elif n in ("ISEQN","ISNEN"): x = p["kn"][d]
        elif n in ("ISEQS","ISNES"): x = K(d)
        elif n=="JMP": x = "-> %d" % (i+1+d-0x8000)
        print(i, n, a, b, c, x)
def find(p, fname):
    """child protos assigned to a field or global named fname (also via KSTR + TSETV, used past 255 constants)"""
    K = lambda d: p["kgc"][len(p["kgc"]) - 1 - d]; reg = {}; strs = {}
    for op,a,c,b in p["bc"]:
        n = ljbc.OPS[op]
        if n=="FNEW": reg[a] = K(b<<8|c)
        elif n=="KSTR": strs[a] = K(b<<8|c)
        elif n=="TSETS" and K(c)==fname and a in reg: return reg[a]
        elif n=="TSETV" and strs.get(c)==fname and a in reg: return reg[a]
        elif n=="GSET" and K(b<<8|c)==fname and a in reg: return reg[a]
    for k in p["kgc"]:
        if isinstance(k, dict) and "bc" in k:
            r = find(k, fname)
            if r: return r
if __name__ == "__main__":
    z = ljbc.zipped(); p = ljbc.parse(z.read(sys.argv[1]))
    for f in sys.argv[2:]:
        q = find(p, f)
        if q: dis(q, f)
        else: print("no", f)
