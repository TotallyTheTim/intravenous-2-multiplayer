"""Reads LuaJIT 2.1 bytecode as data (nothing is executed): protos, constants, and a straight-line symbolic walk
that records every call with its arguments. Used to get the game's animation definitions (frames, speed, loop)."""
import struct, zipfile, io, pathlib
EXE = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 3 Borderline\intravenous3_borderline.exe")
OPS = """ISLT ISGE ISLE ISGT ISEQV ISNEV ISEQS ISNES ISEQN ISNEN ISEQP ISNEP ISTC ISFC IST ISF ISTYPE ISNUM MOV NOT UNM LEN
ADDVN SUBVN MULVN DIVVN MODVN ADDNV SUBNV MULNV DIVNV MODNV ADDVV SUBVV MULVV DIVVV MODVV POW CAT KSTR KCDATA KSHORT KNUM KPRI KNIL
UGET USETV USETS USETN USETP UCLO FNEW TNEW TDUP GGET GSET TGETV TGETS TGETB TGETR TSETV TSETS TSETB TSETM TSETR
CALLM CALL CALLMT CALLT ITERC ITERN VARG ISNEXT RETM RET RET0 RET1 FORI JFORI FORL IFORL JFORL ITERL IITERL JITERL LOOP ILOOP JLOOP JMP""".split()

def zipped():
    d = EXE.read_bytes(); e = d.rfind(b"PK\x05\x06"); sz, off = struct.unpack_from("<II", d, e + 12)
    return zipfile.ZipFile(io.BytesIO(d[e - sz - off:]))

class R:
    def __init__(s, b): s.b, s.i = b, 0
    def u8(s): s.i += 1; return s.b[s.i - 1]
    def uleb(s):
        v = sh = 0
        while True:
            c = s.u8(); v |= (c & 0x7f) << sh; sh += 7
            if c < 0x80: return v
    def take(s, n): s.i += n; return s.b[s.i - n:s.i]

def num(lo, hi): return struct.unpack("<d", struct.pack("<II", lo, hi))[0]
def s32(x): return x - (1 << 32) if x >= 1 << 31 else x
def ktabk(r):
    t = r.uleb()
    if t == 0: return None
    if t in (1, 2): return t == 2
    if t == 3: return s32(r.uleb())
    if t == 4: lo = r.uleb(); return num(lo, r.uleb())
    return r.take(t - 5).decode("latin1")

def parse(b):
    r = R(b); assert r.take(3) == b"\x1bLJ"; r.u8(); flags = r.uleb(); strip = flags & 2
    if not strip: r.take(r.uleb())
    stack = []
    while True:
        n = r.uleb()
        if not n: break
        end = r.i + n; r.u8(); params = r.u8(); r.u8(); nuv = r.u8(); nkgc = r.uleb(); nkn = r.uleb(); nbc = r.uleb()
        if not strip:
            dbg = r.uleb()
            if dbg: r.uleb(); r.uleb()
        bc = [struct.unpack("<BBBB", r.take(4)) for _ in range(nbc)]
        r.take(2 * nuv); kgc = []
        for _ in range(nkgc):
            t = r.uleb()
            if t == 0: kgc.append(stack.pop())
            elif t == 1:
                na, nh = r.uleb(), r.uleb(); tab = {}
                for i in range(na):
                    v = ktabk(r)
                    if v is not None: tab[i] = v
                for _ in range(nh): k = ktabk(r); tab[k] = ktabk(r)
                kgc.append(tab)
            elif t in (2, 3): r.uleb(); r.uleb(); kgc.append(0)
            elif t == 4: r.uleb(); r.uleb(); r.uleb(); r.uleb(); kgc.append(0)
            else: kgc.append(r.take(t - 5).decode("latin1"))
        kn = []
        for _ in range(nkn):
            isnum = r.b[r.i] & 1; c = r.u8(); v = c >> 1        # 33-bit uleb
            if v >= 0x40:
                v &= 0x3f; sh = 6
                while True:
                    c = r.u8(); v |= (c & 0x7f) << sh; sh += 7
                    if c < 0x80: break
            kn.append(num(v, r.uleb()) if isnum else s32(v & 0xffffffff))
        r.i = end
        stack.append(dict(bc=bc, kgc=kgc, kn=kn, params=params))
    return stack.pop()

class Sym:
    def __init__(s, path): s.path = path
    def __repr__(s): return s.path
    def __hash__(s): return hash(s.path)
    def __eq__(s, o): return isinstance(o, Sym) and o.path == s.path

def walk(proto, calls, env=None, depth=0):
    """runs the instructions in order, ignoring jumps: good enough for files that are lists of declarations."""
    R_ = {}; kgc, kn = proto["kgc"], proto["kn"]; K = lambda d: kgc[len(kgc) - 1 - d]
    env = {} if env is None else env
    g = lambda i: R_.get(i, None)
    def copy(t): return {k: v for k, v in t.items()}
    def get(t, k):
        if isinstance(t, dict): return t.get(k)
        if isinstance(t, Sym): return Sym(f"{t.path}.{k}")
        return None
    for op, a, c, b in proto["bc"]:
        name = OPS[op] if op < len(OPS) else "?"; d = b << 8 | c
        if name == "KSTR": R_[a] = K(d)
        elif name == "KSHORT": R_[a] = d - 65536 if d >= 32768 else d
        elif name == "KNUM": R_[a] = kn[d]
        elif name == "KPRI": R_[a] = (None, False, True)[d]
        elif name == "KNIL":
            for i in range(a, d + 1): R_[i] = None
        elif name == "MOV": R_[a] = g(d)
        elif name == "TNEW": R_[a] = {}
        elif name == "TDUP": R_[a] = copy(K(d))
        elif name == "GGET": R_[a] = env.get(K(d), Sym(K(d)))
        elif name == "GSET": env[K(d)] = g(a)
        elif name == "UGET": R_[a] = Sym(f"upvalue{d}")
        elif name == "TGETS": R_[a] = get(g(b), K(c))
        elif name == "TGETB": R_[a] = get(g(b), c)
        elif name == "TGETV": R_[a] = get(g(b), g(c))
        elif name in ("TSETS", "TSETB", "TSETV"):
            t = g(b); key = K(c) if name == "TSETS" else c if name == "TSETB" else g(c)
            if isinstance(t, dict): t[key if not isinstance(key, dict) else str(key)] = g(a)
            elif isinstance(t, Sym): calls.append(("=", f"{t.path}.{key}", [g(a)]))
        elif name == "TSETM":
            t = g(a - 1); start = int(struct.unpack("<d", struct.pack("<d", kn[d]))[0]) & 0xffffffff
        elif name == "FNEW": R_[a] = K(d)
        elif name in ("ADDVN", "SUBVN", "MULVN", "DIVVN"):
            x, y = g(b), kn[c]
            R_[a] = {"ADDVN": lambda: x + y, "SUBVN": lambda: x - y, "MULVN": lambda: x * y, "DIVVN": lambda: x / y}[name]() if isinstance(x, (int, float)) else Sym("expr")
        elif name in ("DIVNV", "SUBNV"):
            x, y = g(b), kn[c]
            R_[a] = (y / x if name == "DIVNV" else y - x) if isinstance(x, (int, float)) and x else Sym("expr")
        elif name in ("CALL", "CALLT", "CALLM", "CALLMT"):
            nargs = d - 1 if name == "CALLT" else c - 1
            if name == "CALLM": nargs = c
            fn = g(a); args = [g(a + 2 + i) for i in range(max(nargs, 0))]          # FR2: one empty slot after the function
            calls.append(("call", fn.path if isinstance(fn, Sym) else "?", args))
            R_[a] = Sym((fn.path if isinstance(fn, Sym) else "?") + "()")
    return env
