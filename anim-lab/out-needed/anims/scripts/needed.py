"""The full list of animations needed. Every player_* and bandit1_* sprite animation (plus what only the story and
civilian characters have) falls in exactly one entry; report.py checks that and builds anims.html / anims.json."""
import re
from cands import C, u1, u2, parts, IDLE

PISTOL = r"(?:mk23|mk4sup|mk4unsup|p89|sw457|vp9)"
CLASSES = [("pistol", PISTOL, "Pistols"), ("revolver", r"revolver", "Revolver"), ("smg", r"(?:mp5|uzi|vector)", "SMGs"),
           ("long", r"(?:ak|m4|famas)", "Assault rifles"), ("shotgun", r"(?:870|auto5|m4s90|sawedoff)", "Shotguns"),
           ("rifle", r"(?:r700|tranq)", "Bolt / tranquilliser rifles"), ("special", r"(?:multilauncher|flaregun|taser|disruptor(?:_bag)?)", "Special weapons"),
           ("thrown", r"(?:throwable|tknife)", "Thrown items"), ("item", r"(?:medkit|painkillers|mine)", "Items in hand")]
GUNS = ("pistol", "revolver", "smg", "long", "shotgun", "rifle")
E = []

def e(who, group, action, cls, pat, loop, speed, rating, clips=(), cands=(), note="", show=None):
    """who: player | goon | story | civ. pat: regex on the sprite name after the character's prefix."""
    E.append(dict(who=who, group=group, action=action, cls=cls, pat=pat, loop=loop, speed=speed, rating=rating,
                  clips=list(clips), cands=list(cands), note=note, show=show))

IK = "Key it in Blender on our rig from straight above: trace the hands (and feet) in the sprite frames and let two-bone IK follow them, the way guns.py holds a gun."
NOGUN = " The player has no 3D gun meshes yet; the line in the pictures is only where the gun goes."

def gun_entries(who, cls, rx, label):
    one = {"pistol": "mk23", "revolver": "revolver", "smg": "mp5", "long": "m4", "shotgun": "870", "rifle": "r700"}.get(cls)
    g = lambda s: rf"{rx}_{s}"
    idle_pat, walk_pat = g(r"idle(?:_breathe)?(?:_regular)?$"), g(r"walk(?:_regular)?$")
    calm_idle, calm_walk = g(r"idle(?:_breathe)?_slow$"), g(r"walk_slow$")
    infix = r"|revolver_slow_" if cls == "revolver" else ""      # the revolver names its calm set the other way round
    if one:
        extra = ["p89"] if cls == "pistol" else []
        judged = f"Judged on the {one}; the other weapons of this class were not compared one by one." + (NOGUN if who == "player" else "")
        e(who, "Held weapons", "idle", label, idle_pat, True, "idle rate of the actor", "close", [f"idle_{k}" for k in [cls] + extra],
          note=judged + " Idle_Loop with the arms solved onto the gun (guns.py).", show=f"{one}_idle_breathe" if cls != "revolver" else "revolver_idle")
        e(who, "Held weapons", "walk", label, walk_pat, True, "from speed", "close", [f"walk_{k}" for k in [cls] + extra],
          note=judged, show=f"{one}_walk")
        e(who, "Weapon actions", "interact / take item", label, g(r"(?:interact|take_item|take)(?:_regular|_slow)?$"), False, "interact 2/s, take 1.5/s", "close",
          [f"interact_{k}" for k in [cls] + extra], note="Composite: the gun idle with the left arm of Interact. The body does not turn into the reach as far as the sprite does.",
          show=f"{one}_interact")
    else:
        rate = "unsure" if cls == "special" else "missing"
        cl = [u1("Idle_Loop", gun="m4")] if cls == "special" else []
        e(who, "Held weapons", "idle", label, idle_pat, True, "idle rate of the actor", "unsure" if cls in ("special", "thrown", "item") else rate,
          cands=cl or [IDLE], note="Not compared side by side. " + ("Re-use the long-gun hold, or add the weapon to guns.py." if cls == "special" else "The unarmed idle does not hold anything in front; the item hand needs IK."))
        e(who, "Held weapons", "walk", label, walk_pat, True, "from speed", "unsure" if cls == "special" else "missing",
          cands=[u1("Walk_Loop", gun="m4")] if cls == "special" else [], note="Re-use the long-gun walk (not compared)." if cls == "special" else "Unarmed walk legs plus a held-item arm pose as an upper-body layer. " + IK)
        e(who, "Weapon actions", "interact / take item", label, g(r"(?:interact|take_item|take)$"), False, "interact 2/s, take 1.5/s", "unsure",
          cands=[u1("Interact", square="ends")], note="Not compared with something in the other hand.")
    if calm_idle and who == "goon":
        if cls == "pistol":
            e(who, "Held weapons, calm (one hand)", "idle", label, calm_idle, True, "idle rate", "close", ["idle_pistol_calm"],
              note="Already in the mod (goon_idle.bin, made by goon_pose.py).", show="mk23_idle_breathe_slow")
            e(who, "Held weapons, calm (one hand)", "walk", label, calm_walk, True, "from speed", "close", ["walk_pistol_calm"],
              note="Composite: walking legs under the mod's calm upper body.", show="mk23_walk_slow")
            e(who, "Held weapons, calm (one hand)", "interact / take / melee", label, g(r"(?:interact|take_item|take|melee)_slow$"), False, "2/s", "missing", note="Calm upper body with a free-hand reach. " + IK)
            e(who, "Held weapons, calm (one hand)", "shoot / reload", label, g(r"(?:shoot|fire|reload.*)_slow(?:_empty)?$"), False, "duration of the action", "missing", note=IK)
        else:
            e(who, "Held weapons, calm (one hand)", "idle / walk", label, g(r"(?:idle(?:_breathe)?|walk)_slow$") + (infix + r"(?:idle|walk)$" if infix else ""), True, "from speed", "unsure",
              cands=[IDLE], note="The game's relaxed holds of this class were not compared; candidate would be goon_pose.py with this gun.")
            e(who, "Held weapons, calm (one hand)", "other calm actions", label, g(r".*_slow(?:_empty)?$") + (infix if infix else ""), False, "duration of the action", "missing", note=IK)
    melee_rate = "missing"
    if cls == "thrown":
        e(who, "Weapon actions", "throw", label, g(r"throw$"), False, "3/s", "unsure", cands=[u1("Punch_Cross", t0=0.0, t1=0.6), u2("OverhandThrow", t0=0.15, t1=0.65)],
          note="Punch_Cross gives the arm going forward; OverhandThrow lunges with the whole body.", show="throwable_throw")
        e(who, "Weapon actions", "melee", label, g(r"melee$"), False, "duration", "unsure", cands=[u1("Punch_Cross"), u1("Sword_Attack")], show="throwable_melee")
    else:
        e(who, "Weapon actions", "melee", label, g(r"melee(?:_regular)?$"), False, "duration", "missing",
          cands=[u2("Melee_Hook"), u1("Sword_Attack")] if cls == "pistol" else [],
          note="The library's hooks and sword swings look nothing like the gun butt from above. " + IK, show="mk23_melee" if cls == "pistol" and who == "player" else None)
    if cls in GUNS or cls == "special":
        e(who, "Weapon actions", "shoot", label, g(r"(?:shoot|fire)(?:_.*)?$"), False, "duration", "unsure", cands=[u1("Idle_Loop", gun=one or "m4"), u1("Pistol_Shoot")],
          note="Only the hold exists: no recoil. A recoil is a few frames of the arms and chest moved back, easy to add in code as a layer.")
        if cls == "pistol":
            e(who, "Weapon actions", "reload / slide rack", label, g(r"(?:reload.*|slide_rack)$"), False, "duration of the reload", "unsure", ["reload_pistol"] if who == "player" else [],
              cands=[u1("Pistol_Reload")], note="Pistol_Reload holds the arms far more stretched than the sprite.", show="mk23_reload_fast" if who == "player" else "mk23_reload")
        else:
            e(who, "Weapon actions", "reload", label, g(r"reload.*$"), False, "duration of the reload", "missing", cands=[u1("Pistol_Reload")] if cls == "long" else [],
              note="The library has no long-gun reload. " + IK)
    # prone, for every class
    e(who, "Prone", "prone idle / crawl", label, g(r"prone_(?:idle(?:_breathe)?|walk|crawl)$"), True, "from speed", "missing",
      note="One lying-face-down base pose per hold, the arms by IK; legs from Swim_Fwd_Loop, much smaller.")
    e(who, "Prone", "prone actions (shoot, reload, interact, take, use, throw)", label, g(r"prone_.*$"), False, "duration", "missing", note="Upper-body layers over the prone base pose. " + IK)
    e(who, "Items", "use", label, g(r"(?:use|place)$"), False, "duration", "missing" if cls == "item" else "unsure",
      cands=[u2("Consume", square=True)] if cls == "item" else [], note="Consume reaches out, not to the mouth; a hand-to-face IK pose would do it.")

def everyone(who):
    e(who, "Unarmed", "idle", "Unarmed", r"unarmed_idle$", True, "idle rate of the actor", "close", ["idle_unarmed"],
      note="Idle_Loop turned square to the view (the mod's idle.bin is the same clip not squared).")
    e(who, "Unarmed", "walk", "Unarmed", r"(?:unarmed_walk|(?:sb2_)?legs_walk)$", True, "from speed (legs cycle)", "close", ["walk_unarmed"],
      note="Walk_Loop, as in the mod. legs_walk is the same clip's legs under another upper body (per-part weights in blend.lua).", show="unarmed_walk")
    e(who, "Unarmed", "run", "Unarmed", r"unarmed_run$", True, "from speed", "unsure", ["run_sprint"], cands=[u1("Sprint_Loop"), u1("Jog_Fwd_Loop")],
      note="Both lean forward; the sprite stays upright and swings the shoulders. Sprint_Loop is what the blending uses for now.")
    e(who, "Unarmed", "melee", "Unarmed", r"unarmed_melee$", False, "duration", "unsure",
      cands=[parts(u1("Punch_Cross", t0=0.2, t1=0.6, count=4, square=True), u1("Punch_Jab", t0=0.2, t1=0.6, count=4, square=True)), u1("Punch_Jab")],
      note="The punching arm goes diagonally instead of straight ahead.")
    e(who, "Unarmed", "interact / take item", "Unarmed", r"unarmed_(?:interact|take_item)$", False, "interact 2/s, take 1.5/s", "close", ["interact", "take_item"],
      note="Interact, first and last pose squared to the view. The reach matches.", show="unarmed_interact")
    e(who, "Unarmed", "kick", "Unarmed", r"(?:(?:sb2_)?legs_kick|kick)$", False, "legs kick 2.5/s", "missing", note="No kick in either library. Three keys of one leg are enough from above.")
    for c, rx, label in CLASSES: gun_entries(who, c, rx, label)

# ------------------------------------------------------------------------------------------------ player
everyone("player")
P = "player"
e(P, "Movement", "vault (climb)", "-", r"climb$", False, "climbPlayback", "unsure", ["vault_climbup", "vault_climbup_mirror"], cands=[u2("ClimbUp_1m"), u2("NinjaJump_Start")],
  note="ClimbUp_1m turns the chest up to 117 degrees and dips below the floor. Used by the blending for now (both arm variants).")
e(P, "Movement", "climb over high wall", "-", r"climb_wall$", False, "0.4/s", "unsure", cands=[u2("ClimbUp_1m"), u2("NinjaJump_Start")], note="Same clip, same problems.")
e(P, "Movement", "vent", "-", r"vent$", False, "duration", "missing", cands=[u1("Swim_Fwd_Loop")], note="A crawl into the vent: the prone base pose plus IK hands.")
e(P, "Prone", "prone crawl (no weapon)", "Unarmed", r"crawl$", True, "from speed", "missing", cands=[u1("Swim_Fwd_Loop"), u1("Crouch_Fwd_Loop")], note="Swim_Fwd_Loop spreads far wider. Hand-key a crawl (4 to 6 keys, mirrored).")
e(P, "Prone", "prone idle (no weapon)", "Unarmed", r"crawl_idle$", True, "idle rate", "unsure", cands=[u1("Swim_Fwd_Loop", t0=0.0, t1=0.04)], note="One frame of Swim_Fwd_Loop: the legs lie wider than the sprite's.")
e(P, "Prone", "prone interact / take", "Unarmed", r"crawl_(?:interact|take_item)$", False, "2/s", "missing", note="One-arm layer over the prone base pose.")
e(P, "Body", "get up", "-", r"get_up$", False, "duration", "unsure", cands=[u2("LayToIdle"), u1("Sitting_Exit")], note="LayToIdle starts alike (on the back) but rolls onto the side.")
e(P, "Takedowns", "choke", "-", r"choke$", False, "duration", "missing", cands=[u2("Idle_FoldArms_Loop", square=True)], note="A pair animation: hand-key attacker and victim together.")
e(P, "Takedowns", "kill", "-", r"kill$", False, "duration", "missing", cands=[u2("Melee_Hook")], note="Pair animation, hand-keyed.")
e(P, "Takedowns", "finish off (on the ground)", "-", r"(?:legs_finish_off|kick_legs_special|sb2_kick_legs_special)$", False, "duration", "missing", note="Stomp: one leg, few keys.")
e(P, "Body", "grab / carry body", "-", r"grab_body$", False, "4/s", "unsure", cands=[u2("Farm_Harvest", square=True), u1("PickUp_Table", square=True)])
e(P, "Body", "death", "-", r"death(?:_\d+|_headshot)?$", False, "1 to 2/s", "unsure", cands=[u1("Death01"), u2("Hit_Knockback")],
  note="Both end flat on the back. Better: give the player the goons' ragdoll (ragdoll.lua works on bone names; it needs the player's bone tails).", show="death_2")
e(P, "Story", "hide pistol", "Pistols", r"hide_pistol$", False, "duration", "missing", note=IK)
e(P, "Story", "interrogate", "-", r"(?:mk23|m4)_interrogate.*$", False, "duration", "missing", note="Pair animations, hand-keyed.")
e(P, "Story", "stressed", "Pistols", r"mk23_stressed$", False, "duration", "missing", note=IK)
e(P, "Tools", "lockpick start / loop / finish", "-", r"lockpick_(?:start|loop|finish)$", False, "duration", "missing", cands=[u1("Fixing_Kneeling", t0=0.3, t1=0.7, square=True)],
  note="Fixing_Kneeling kneels and works low; from above the arms do not match. Two hands at the lock by IK.", show="lockpick_loop")
e(P, "Items", "inhaler use", "-", r"inhaler_use(?:_prone(?:_final)?)?$", False, "duration", "missing", cands=[u2("Consume", square=True)], note="Hand to mouth by IK.", show="inhaler_use")
e(P, "Items", "drink", "-", r"gesture_drink$", False, "duration", "missing", cands=[u2("Consume", square=True)], note="Hand to mouth by IK.")
e(P, "Body", "vomit", "-", r"vomit$", False, "0.75/s", "unsure", cands=[u2("Farm_Harvest", square=True), u2("Farm_PlantSeed", square=True)], note="Bends much further than the sprite.")
e(P, "Gestures", "talking gestures 1-4, 6-8", "-", r"gesture_regular_[1-46-8]$", False, "1/s", "unsure", cands=[u1("Idle_Talking_Loop", square=True)], show="gesture_regular_1")
e(P, "Gestures", "talking gesture 5", "-", r"gesture_regular_5$", False, "1/s", "missing", cands=[u1("Idle_Talking_Loop", square=True)], note=IK)
e(P, "Gestures", "yes (nod)", "-", r"gesture_regular_yes$", False, "1/s", "close", ["gesture_yes"], note="Idle with the neck and head of the Yes clip. Subtle, as in the sprite.")
e(P, "Gestures", "no (head shake)", "-", r"gesture_regular_no$", False, "1/s", "close", ["gesture_no"], note="Idle_No_Loop.")
e(P, "Gestures", "knock", "-", r"knock$", False, "duration", "unsure", cands=[u1("Interact", mirror=True, square=True)], note="Straight arm where the sprite's is bent.")
e(P, "Phone", "phone start / idle / end / gestures", "-", r"phone_.*$", False, "1/s", "unsure", cands=[u2("Idle_TalkingPhone_Loop", square=True)], note="Raises both arms; the sprite uses one.", show="phone_idle")

# ------------------------------------------------------------------------------------------------ goons (bandit1 stands for all)
everyone("goon")
G = "goon"
e(G, "Movement", "vault (climb)", "-", r"climb$", False, "climbPlayback", "unsure", cands=[u2("ClimbUp_1m")], note="As for the player.")
e(G, "Body", "death", "-", r"death_\d+$", False, "1 to 2/s", "ragdoll", note="The physics ragdoll (ragdoll.lua) already covers goons falling dead.", show="death_1")
e(G, "Body", "picked up / carried", "-", r"picked_up$", False, "-", "ragdoll", note="The ragdoll body follows the carrier. No carried pose of its own yet.")
e(G, "Body", "wake up (consciousness)", "-", r"consciousness$", False, "0.8/s", "unsure", cands=[parts(u2("Hit_Knockback", count=6), u2("LayToIdle", count=12)), u2("LayToIdle")],
  note="LayToIdle gets up differently. Start it from the ragdoll pose with a short blend.")
e(G, "Body", "knockdown backward", "-", r"knockdown_backward$", False, "5/s", "unsure", cands=[parts(u2("Hit_Knockback", count=8), u2("LayToIdle", count=7)), u2("Hit_Knockback")],
  note="Falls alike but does not get up alike. The ragdoll can do the fall.")
e(G, "Body", "knockdown forward / side", "-", r"knockdown_(?:forward|side)$", False, "5/s", "missing", cands=[u1("Roll")], note="Ragdoll for the fall, hand-keyed get-up.", show="knockdown_forward")
e(G, "Takedowns", "being choked / killed", "-", r"receive_(?:choke|kill)$", False, "duration", "missing", cands=[u1("Death01")],
  note="The victim half of the player's takedowns: key them together. Only the final fall is like anything; the ragdoll can do that.", show="receive_choke")
e(G, "Grenade", "throw grenade", "-", r"throw_grenade$", False, "1/s", "unsure", cands=[u2("OverhandThrow")], note="Lunges forward; the sprite's goon stays put.")
e(G, "Sitting", "sit breathe / sit down", "-", r"idle_sit_(?:breathe|down1|down2)$", False, "1/s", "unsure", cands=[u1("Sitting_Idle_Loop")], note="Legs fit, arms differ.", show="idle_sit_breathe")

# ------------------------------------------------------------------------------------------------ only story and civilian characters
S = "story"
e(S, "Story (Gideon)", "knocked down, waking up", "-", r"gideon:(?:consciousness|knockdown_\w+)$", False, "5/s", "unsure", cands=[u2("LayToIdle")], note="Same as the goons'.", show="gideon:consciousness")
e(S, "Story (Gideon)", "being choked / killed", "-", r"gideon:receive_(?:choke|kill)$", False, "duration", "missing", show="gideon:receive_choke", note="As for the goons.")
e(S, "Story (Gideon)", "hospital bed / lying bloodied", "-", r"gideon:(?:hospital_bed|lying_bloodied)$", False, "-", "missing", note="Still poses: key by hand.", show="gideon:lying_bloodied")
e(S, "Story (Gideon)", "second inhaler animation", "-", r"gideon:inhaler_use_2$", False, "duration", "missing", note="Hand to mouth by IK.")
e(S, "Story (Sean)", "plant bomb", "-", r"sean:plant_bomb$", False, "duration", "unsure", cands=[u1("Fixing_Kneeling", square=True)], note="Not compared before; look at the candidate.")
C_ = "civ"
e(C_, "Civilians", "scared gestures (Pablo, Dave)", "-", r"(?:pablo|dave):gesture_scared.*$", False, "1/s", "missing", note="Hands-up and cowering poses, hand-keyed.", show="pablo:gesture_scared_idle")
e(C_, "Civilians", "dance", "-", r"ped1:dance_\d$", True, "random", "unsure", cands=[u1("Dance_Loop")], show="ped1:dance_1")
e(C_, "Civilians", "prepare food", "-", r"chef:prep_food$", True, "1/s", "unsure", cands=[u1("Idle_Talking_Loop", square=True), u1("Fixing_Kneeling", square=True)])
e(C_, "Civilians", "DJ", "-", r"dj:do_dj$", True, "1/s", "missing", cands=[u1("Idle_Talking_Loop", square=True)], note="Hands on the decks by IK.")
e(C_, "Civilians", "sitting and standing gestures", "-", r"civ:(?:sit|stand)_\d+$", False, "1/s", "missing", note="Not compared with any clip; Sitting_Idle_Loop and Idle_Talking_Loop are the ones to try.", show="civ:sit_1")
e(C_, "Prologue", "Baldie and tourist", "-", r"(?:baldie:(?:death|idle_to_pistol|laying_.*|pistol_.*|receive_shot)|tourist:sitting_.*)$", False, "1/s", "missing",
  note="Not compared with any clip.", show="baldie:laying_idle")
e(C_, "Civilians", "headshot death (Pablo, Dave)", "-", r"(?:pablo|dave):death_headshot$", False, "1.5/s", "unsure", cands=[u1("Death01")], note="The goons' ragdoll would do it, if these actors get one.")
e(C_, "Civilians", "talking gestures (Dave)", "-", r"dave:gesture_regular_\d$", False, "1/s", "unsure", cands=[u1("Idle_Talking_Loop", square=True)], note="As the player's talking gestures.")
STORY = {"gideon": "player", "sean": "player", "pablo": "goon", "dave": "goon", "civ": "both", "ped1": "both", "chef": "both", "dj": "both", "baldie": "both", "tourist": "both"}
