"""python -B sweep.py ids...: every candidate alone, then a greedy combination. Writes sweep_<id>.json"""
import sys, json, multiprocessing
import harness as H
L = H.L
TOPS = ("shirt_open", "tshirt", "uniform_shirt", "tank_top", "biker_jacket", "track_jacket", "suit_jacket", "casual_jacket", "field_shirt")
HATS = ("cap_brim", "hair_ginger", "beanie", "chef_hat")
def candidates(lab, cid):
    items = [i for i, _ in lab.char(cid)["items"]]; top = next(i for i in items if i in TOPS)
    T, S, D, HAT, HOOD = L.TOP, L.SHIRT, L.DARK, L.HAT, L.HOOD
    hoodlike = {} if "hood_collar" in items else dict(like={"hood": "top"})
    c = {}
    if top in ("shirt_open", "tshirt", "uniform_shirt", "field_shirt"):
        for v in (3.5, 5.0, 8.0, 11.0, 15.4): c[f"sleeve {v}"] = dict(opts={top: dict(sleeve=v)})
    if top.endswith("jacket"):
        for v in (8.0, 12.0): c[f"sleeve {v}"] = dict(add={"sleeve_cuffs": dict(at=v, wide=1.2, thick=0.3)}, like={"cuff": "top"})
    for v in (0.15, 0.8, 1.1): c[f"top thick {v}"] = dict(opts={top: dict(thick=v)})
    c["hood down"] = dict(add={"hood_bag": dict(mat=T, depth=1.8)})
    c["hood small"] = dict(add={"hood_bag": dict(mat=T, half=3.0, drop=5.0, depth=1.0)})
    c["hood rim"] = dict(add={"hood_rim": {}}, **hoodlike)
    c["hood up"] = dict(add={"hood_up": {}}, **hoodlike)
    if "hood_collar" not in items: c["hood collar"] = dict(add={"hood_collar": {}}, **hoodlike)
    else:
        c["no hood collar"] = dict(drop=["hood_collar"])
        for n, v in (("collar small", dict(reach=3.8, wide=2.0)), ("collar big", dict(reach=5.2, wide=3.0)), ("collar thick", dict(thick=1.6))): c[n] = dict(opts={"hood_collar": v})
    for n, m in (("top", T), ("shirt", S), ("dark", D)):
        if n == "shirt" and not ({"apron", "dress_shirt", "socks"} & set(items)): continue
        c[f"collar ring {n}"] = dict(add={"collar_ring": dict(mat=m)})
    c["belt dark"] = dict(add={"belt": {}}); c["belt wide"] = dict(add={"belt": dict(half=1.1, z=30.2)})
    if "plate_carrier" not in items:
        c["vest top colour"] = dict(add={"plate_carrier": dict(pouch=False, thick=0.4)}, like={"vest": "top"})
        c["vest dark"] = dict(add={"plate_carrier": dict(pouch=False, thick=0.4)}, like={"vest": "dark"})
    else:
        for n, v in (("carrier thin", dict(thick=0.45)), ("carrier thick", dict(thick=1.2)), ("carrier wide", dict(half=6.0)), ("no pouches", dict(pouch=False))):
            c[n] = dict(opts={"plate_carrier": v})
        c["no carrier"] = dict(drop=["plate_carrier"])
    hat = next((i for i in items if i in HATS), None)
    if hat == "cap_brim":
        for n, v in (("cap flat", dict(thick=0.2)), ("cap tall", dict(thick=1.1)), ("brim long", dict(brim=3.2)), ("brim short", dict(brim=1.2)), ("cap low", dict(front=47.8))):
            c[n] = dict(opts={hat: v})
        c["beanie instead"] = dict(drop=[hat], add={"beanie": {}})
    if hat == "hair_ginger":
        for n, v in (("hat thin", dict(thick=0.3)), ("hat thick", dict(thick=1.1)), ("bob big", dict(bob=1.3)), ("hat low", dict(front=47.6))): c[n] = dict(opts={hat: v})
    if hat == "chef_hat":
        for h, r, f in ((4.4, 3.2, 0.8), (5.2, 3.4, 0.9), (5.2, 3.4, 1.6), (6.0, 3.7, 1.2), (4.4, 3.6, 1.4), (6.5, 3.3, 0.8)):
            c[f"toque h{h} r{r} f{f}"] = dict(drop=[hat], add={"toque": dict(height=h, radius=r, fwd=f)})
    for hair in ("hair_short", "hair_crop", "hair_ring"):
        if hair in items and not hat:
            for v in (0.15, 0.9, 1.3): c[f"hair thick {v}"] = dict(opts={hair: dict(thick=v)})
            c["beanie over hair"] = dict(add={"beanie": {}}, like={"hat": "hair"})
            c["cap over hair"] = dict(add={"cap_brim": dict(brim=1.6)}, like={"hat": "hair"})
    if "apron" in items:
        for n, v in (("apron wide", dict(wide=7.0)), ("apron narrow", dict(wide=4.5)), ("apron long", dict(low=14.0)), ("apron thick", dict(thick=0.8))): c[n] = dict(opts={"apron": v})
        for x, z in ((1.7, 35.0), (2.0, 32.0), (1.5, 38.0)): c[f"squares x{x} z{z}"] = dict(add={"squares": dict(x=x, z=z)})
    if "shorts" in items:
        for v in (13.0, 19.5): c[f"shorts to {v}"] = dict(opts={"shorts": dict(to=v)})
    for leg in ("trousers", "jeans", "combat_trousers", "suit_trousers"):
        if leg in items:
            for v in (0.1, 0.8): c[f"legs thick {v}"] = dict(opts={leg: dict(thick=v)})
    for v in (0.3, 0.6): c[f"build {v}"] = dict(opts={"body": dict(build=v)})
    return c

def merge(a, b):
    out = {k: dict(v) if isinstance(v, dict) else list(v) for k, v in a.items()}
    for k, v in b.items():
        if k == "drop": out[k] = out.get(k, []) + v
        elif k in ("opts", "add"):
            d = out.setdefault(k, {})
            for i, o in v.items(): d[i] = {**d.get(i, {}), **o}
        else: out[k] = {**out.get(k, {}), **v}
    return out

lab = None
def run(cid):
    global lab
    lab = lab or H.Lab()
    base = lab.evaluate(cid)[0]; t0 = H.total(base); c = candidates(lab, cid); got = {}
    for n, ch in c.items():
        try: sc = lab.evaluate(cid, ch)[0]
        except Exception as e: print(cid, n, "FAILED", repr(e), flush=True); continue
        got[n] = dict(gain=H.total(sc) - t0, line=H.line(sc))
    chosen = []; change = {}; best = t0
    for n in sorted(got, key=lambda n: -got[n]["gain"]):
        if got[n]["gain"] < 0.25 or len(chosen) >= 4: break
        if any(n.split()[0] == m.split()[0] for m in chosen): continue
        trial = merge(change, c[n]); t = H.total(lab.evaluate(cid, trial)[0])
        if t > best + 0.2: chosen.append(n); change = trial; best = t
    final = lab.evaluate(cid, change)[0]
    (H.HERE / f"sweep_{cid}.json").write_text(json.dumps(dict(base=H.line(base), final=H.line(final), total=[t0, best], chosen=chosen, change=change, each=got), indent=1))
    print(cid, f"{t0:.2f} -> {best:.2f}", chosen, " | top5", [(n, round(got[n]["gain"], 2)) for n in sorted(got, key=lambda n: -got[n]["gain"])[:5]], flush=True)

if __name__ == "__main__":
    ids = sys.argv[1:] or H.W.GOONS + H.W.CIVILIANS
    H.Lab()                                   # the cache, once
    with multiprocessing.Pool(8) as p: list(p.imap_unordered(run, ids, chunksize=1))
