"""Simplified guns held with two-bone IK. Exec'd by anim_export.py (shares rig, aim, twist, upd) when GUN is set.
   Units are game pixels: f = forward of the head's centre, r = to the character's right, z = up from the gun's line.
   Lengths follow the game's own idle sprites (distance from head centre to muzzle)."""
import math
from mathutils import Vector

PISTOL = dict(turn=-6,  r=1.0, grip=11.0, support=None)
SMG    = dict(turn=-11, r=1.5, grip=10.0, support=16.0)
LONG   = dict(turn=-15, r=1.5, grip=10.0, support=17.0)
GUNS = {
    "p89":      dict(PISTOL),
    "mk23":     dict(PISTOL),
    "revolver": dict(PISTOL),
    "mp5":      dict(SMG),
    "m4":       dict(LONG),
    "870":      dict(LONG),
    "r700":     dict(LONG),
}
GUNZ = float(os.environ.get("GUNZ", "-2"))       # the gun's height against the shoulders

# how the gun is carried while the clip plays: degrees, game pixels, and how much of the clip's shoulder turn stays
STEADY = dict(down=0, yaw=0, sway=0, side=0.0, pull=0.0, bob=0.0, shoulders=0.25)
MOVES = {"Sprint_Loop": dict(down=28, yaw=-12, sway=16, side=1.5, pull=1.5, bob=2.0, shoulders=0.55)}
_b = rig.data.bones
LEAD = ((_b["UpperArm.L"].head_local.y + _b["UpperArm.R"].head_local.y) - (_b["Head"].head_local.y + _b["Head"].tail_local.y)) / 2   # head ahead of shoulders, standing
def at(o, f, r, z): return Vector((o.x - r, o.y - f, o.z + z))       # the rig faces -y, its left is +x

def two_bone(q, wrist, pole):
    up, fore = rig.pose.bones[f"UpperArm.{q}"], rig.pose.bones[f"ForeArm.{q}"]
    S = up.head.copy(); L1, L2 = up.length, fore.length; d = wrist - S; dist = d.length; u = d.normalized()
    reach = min(max(dist, abs(L1 - L2) + 1e-3), L1 + L2 - 1e-3)
    a = (L1 * L1 - L2 * L2 + reach * reach) / (2 * reach); h = math.sqrt(max(L1 * L1 - a * a, 0.0))
    v = Vector(pole); v = (v - u * v.dot(u)).normalized()
    E = S + u * a + v * h
    aim(f"UpperArm.{q}", E - S); aim(f"ForeArm.{q}", wrist - rig.pose.bones[f"ForeArm.{q}"].head)
    return max(dist - (L1 + L2), 0.0)

def hold(name):
    """turn the body, put the gun in front of the head, bring both hands to it. Returns where the gun sits (gunart.py draws it) and how far each hand fell short."""
    g = GUNS[name]
    def shoulders(): return rig.pose.bones["UpperArm.L"].head.copy(), rig.pose.bones["UpperArm.R"].head.copy()
    L, R_ = shoulders(); have = math.degrees(math.atan2(L.y - R_.y, L.x - R_.x))
    mv = MOVES.get(action, STEADY)
    s = max(-1.0, min(1.0, (swing_at() - MID) / AMP))          # where in the stride: -1 left arm forward .. 1 right arm forward
    by = g["turn"] + mv["shoulders"] * have - have             # both hands are on the gun, so only part of the clip's shoulder turn stays
    twist("Chest", by); twist("Head", -by)
    L, R_ = shoulders(); sm = (L + R_) / 2
    # the gun rides with the shoulders, not the head, which runs ahead of them when he leans into a sprint
    o = Vector((sm.x, sm.y - LEAD, sm.z + GUNZ)); r = g["r"]
    yaw_, down = math.radians(mv["yaw"] - mv["sway"] * s), math.radians(mv["down"])        # muzzle right, muzzle down
    Rx = Matrix(((1, 0, 0), (0, math.cos(down), math.sin(down)), (0, -math.sin(down), math.cos(down))))
    Rz = Matrix(((math.cos(yaw_), math.sin(yaw_), 0), (-math.sin(yaw_), math.cos(yaw_), 0), (0, 0, 1)))
    M = Rz @ Rx; pivot = Vector((0.0, g["grip"], 0.0))                                      # gun space (r, f, z), turning about the grip
    shift = Vector((-mv["side"] * s, -mv["pull"], mv["bob"] * (abs(s) - 0.5)))
    def on(f, dr, z):                                          # a point on the gun, after the tilt and sway
        v = M @ (Vector((dr, f, z)) - pivot) + pivot + shift
        return at(o, v.y, r + v.x, v.z)
    miss = {}
    miss["R"] = two_bone("R", on(g["grip"] - 2.5, 2.0, -1.5), (-1.0, 0.3, -0.8)); aim("Hand.R", on(g["grip"] + 1.5, 0.0, -1.5) - rig.pose.bones["Hand.R"].head)
    if g["support"] is None:                          # pistols: the left hand cups the right one
        wl = on(g["grip"] - 2.0, -2.5, -2.5); tip = on(g["grip"] + 1.0, 0.5, -2.5)
    else:
        wl = on(g["support"] - 2.0, -3.0, -2.0); tip = on(g["support"] + 0.5, 3.0, -2.0)
    miss["L"] = two_bone("L", wl, (1.0, 0.3, -0.8)); aim("Hand.L", tip - rig.pose.bones["Hand.L"].head)
    return (at(o + Vector((-shift.x, -shift.y, shift.z)), 0.0, r, 0.0), M, pivot), miss                  # the gun is centred r to the right of the head
