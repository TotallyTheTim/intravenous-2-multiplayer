"""Hand-made judgements for the wardrobe catalogue (read by build_wardrobe.py).
Colour ramps are hex values seen in the sprites; the build checks every one against the wearer's frames."""

# ---------------------------------------------------------------- ITEMS
# id: (category, name, A-confidence %, [(alternative, %)], note)
ITEMS = {
 # head
 "balaclava":   ("head", "Balaclava with eye slit", 92, [("gas mask / full hood", 4)], "Skin shows through a narrow slit at the front."),
 "cap_brim":    ("head", "Baseball cap", 85, [("hard hat / helmet", 5)], "Comes off the head as its own shape in some death poses (truck, merc, dj)."),
 "beanie":      ("head", "Knit beanie", 55, [("short dyed hair", 30), ("hood", 10)], "Only a few top-down pixels."),
 "chef_hat":    ("head", "Chef's hat (white)", 90, [("white cap", 8)], ""),
 "headphones": ("head", "Headphones", 90, [("ear defenders", 8)], "Two grey blocks beside the head, worn over a hat."),
 "sunglasses": ("head", "Night-vision goggles", 60, [("dark glasses", 30)], "Sean only. The bodyguard wears none: that dark band is the top of his dress shirt."),
 "earpiece":    ("head", "Radio earpiece with wire", 70, [("shirt collar tip", 15), ("grey hair at the temple", 10)], "Light grey pixels on one side of the head only."),
 "bandage":     ("head", "Head bandage over one eye", 97, [], "Clear in the portraits, the menu art and the hospital-bed sprite."),
 "glasses_round": ("head", "Round glasses", 95, [], "Portrait only; no glasses pixels can be seen in the sprite."),
 # hair
 "hair_short":  ("hair", "Short swept hair", 85, [("flat cap", 8)], "Police, biker, bodyguard, Steve, civilians."),
 "hair_ginger": ("head", "Bobble beanie (Santa-hat style)", 90, [("ginger hair", 5)], "Corrected from the review: a woolly hat with a bobble on top, not hair. It is knocked off in death poses 6 and 7."),
 "hair_crop":   ("hair", "Very short dark hair (crop)", 55, [("dark watch cap", 35)], "Gideon's portraits show short dark hair."),
 "hair_ring":   ("hair", "Balding: hair only round the back", 70, [("brown collar / hood", 10), ("cap pushed back", 10)], ""),
 "beard": ("hair", "Beard (optional feature)", 0, [], "Not worn by anyone by default (portraits ignored, Sean has none). Built as an optional 3D feature in the wearer's hair colours."),
 "moustache": ("hair", "Moustache (optional feature)", 0, [], "Not worn by anyone by default (portraits ignored). Built as an optional 3D feature in the wearer's hair colours."),
 # upper body
 "shirt_open":  ("torso", "Short-sleeve shirt worn open over a bare chest", 65, [("closed T-shirt torn open by the shot", 25), ("open vest", 5)], "Back views look like a plain T-shirt; the front-lying death poses show a strip of bare chest and belly."),
 "hood_collar": ("torso", "Hood lying on the upper back", 45, [("turned-up collar", 35), ("small backpack", 8)], "Bright crescent behind the head, seen from above only."),
 "tshirt":      ("torso", "Short-sleeve T-shirt / polo", 80, [("short-sleeve shirt with buttons", 12)], "Closed top, bare forearms."),
 "uniform_shirt": ("torso", "Short-sleeve uniform shirt with shoulder patches", 85, [("T-shirt with shoulder pads", 8)], ""),
 "badge": ("torso", "Military-style awards on the chest", 85, [("badge / name tag", 10)], "Ribbons or medals: a few white-lilac pixels and one orange one."),
 "tank_top":    ("torso", "Sleeveless top (tank top)", 88, [("sports vest / bib", 8)], "Arms are skin from the shoulder."),
 "biker_jacket": ("torso", "Leather biker jacket with red leather pads", 90, [("varsity jacket", 5)], "Red pads on shoulders and sleeves, leather on the front too."),
 "track_jacket": ("torso", "Tracksuit jacket with light side stripes", 88, [("biker leathers", 4)], ""),
 "suit_jacket": ("torso", "Suit jacket", 92, [("long coat", 5)], ""),
 "dress_shirt": ("torso", "White dress shirt", 90, [], "Shows as a V at the neck; from above its collar is the dark and white band in front of the head."),
 "tie":         ("torso", "Necktie", 90, [("lanyard", 5)], "Blue on the bodyguard. The suited civilian's chest is red, which may be a tie (35%) or only blood."),
 "casual_jacket": ("torso", "Casual jacket, open or zipped", 70, [("sweater", 20), ("waistcoat", 5)], "Dark outer layer on story characters and civilians."),
 "field_shirt": ("torso", "Field shirt with rolled-up sleeves", 75, [("T-shirt plus light armbands", 15)], ""),
 "sleeve_cuffs": ("torso", "Rolled sleeve cuffs (light lining) at the elbow", 50, [("white armband / tape", 25), ("elbow pads", 15)], "A light band round each upper arm."),
 "plate_carrier": ("torso", "Plate carrier / chest rig", 85, [("padded vest", 10)], "The front is never shown clearly. Its wearers also have a hood behind the neck."),
 "apron":       ("torso", "White apron", 90, [("white T-shirt", 6)], "White at the front only; the back view shows the maroon shirt."),
 "hospital_gown": ("torso", "Hospital gown", 85, [("pyjama top", 10)], ""),
 # hands
 "gloves":      ("hands", "Fingerless tactical gloves with long cuffs", 65, [("forearm guards", 20), ("wrist watch / tattoo", 8)], "Portrait and menu art of Gideon show fingerless gloves."),
 # legs
 "trousers":    ("legs", "Plain trousers", 90, [("cargo trousers", 8)], "Pockets cannot be told apart at this size."),
 "jeans":       ("legs", "Jeans", 80, [("blue work trousers", 17)], ""),
 "combat_trousers": ("legs", "Combat / cargo trousers", 65, [("plain trousers", 30)], "Judged mostly from the tactical kit they go with."),
 "suit_trousers": ("legs", "Suit trousers", 90, [], "Match the suit jacket."),
 "track_bottoms": ("legs", "Tracksuit bottoms with side stripes", 90, [], ""),
 "shorts":      ("legs", "Shorts", 95, [("kilt", 1)], "Bare shins below."),
 "socks":       ("legs", "White socks", 80, [("shoe collar", 15)], ""),
 "belt":        ("legs", "Waist belt", 70, [("shirt hem shadow", 25)], "A dark line at the waist."),
 # feet
 "boots":       ("feet", "Ankle boots", 70, [("shoes", 28)], "Boot and shoe look the same from above; the death poses reuse one foot shape."),
 "dress_shoes": ("feet", "Leather dress shoes", 70, [("boots", 28)], ""),
 "sneakers":    ("feet", "Sneakers", 80, [("shoes", 17)], ""),
 "kitchen_shoes": ("feet", "Pale work clogs / sneakers", 55, [("sneakers", 40)], ""),
}

# ---------------------------------------------------------------- COLOURWAYS
# (item, colourway): (ramp dark->light, crop (anim, region))
# regions: head torso legs feet (death pose seen from behind), ihead (idle head), front, full
def C(ramp, anim, region="full"): return (ramp.split(), anim, region)
D = "1e1921"
COL = {
 ("balaclava","olive grey"):   C("1e1921 332f3a 4e4a4e 757161 a9a682", "bandit3_unarmed_idle", "ihead"),
 ("balaclava","teal"):         C("1e1921 1e323c 2c4267 26716d 59ab90", "player_unarmed_idle", "ihead"),
 ("cap_brim","red"):           C("57151d 8f1a29 b53a4a c25b69", "truck_unarmed_idle", "ihead"),
 ("cap_brim","dark olive"):    C("1e1921 1f2724 2a3228 384234", "merc_unarmed_idle", "ihead"),
 ("cap_brim","dark red (knit look)"): C("330310 530d0d 7c1717", "ped1_unarmed_idle", "ihead"),
 ("cap_brim","blue, worn backwards"): C("080713 242b36 344679 5b72b3", "dj_unarmed_idle", "ihead"),
 ("cap_brim","yellow olive"):  C("403424 6a5b3c 867944 979041 a3a03c", "tourist_unarmed_idle", "ihead"),
 ("cap_brim","moss green (no visible brim)"): C("52522d 738622 b3ac5c", "brother_ak_idle_breathe", "full"),
 ("cap_brim","light grey"):    C("363628 635d43 807c6b 9b9a8e", "civ_stand_6", "full"),
 ("beanie","dark teal"):       C("1e1921 1e323c 2c4267 26716d", "civ_sit_1", "full"),
 ("beanie","dark grey"):       C("1e1921 332e3d 5a5866", "pablo_unarmed_idle", "ihead"),
 ("chef_hat","white"):         C("354459 5a7482 9aafb9 bbd3de", "chef_unarmed_idle", "ihead"),
 ("headphones","grey"):        C("2e2e32 a39b9b", "dj_unarmed_idle", "ihead"),
 ("sunglasses","blue grey"):   C("373d54 4b5173", "sean_unarmed_idle", "ihead"),
 ("earpiece","light grey"):    C("535a5e 767d81 a19d9d", "bodyg_unarmed_idle", "ihead"),
 ("bandage","white"):          C("d0c4ae f9f3ec effdff", "gideon_hospital_bed", "bedhead"),
 ("glasses_round","gold / tortoise"): C("", "portrait_prologue_tourist"),
 ("hair_short","dark brown"):  C("1e1921 3a2425 553333", "police_unarmed_idle", "ihead"),
 ("hair_short","ginger brown"):C("2b1010 512313 6b3817 885620", "motor_unarmed_idle", "ihead"),
 ("hair_short","mid brown (bodyguard)"): C("291c1c 3c2b26 543d36", "bodyg_unarmed_idle", "ihead"),
 ("hair_short","warm brown (Sean)"): C("19141c 3a2425 553333", "sean_unarmed_idle", "ihead"),
 ("hair_short","chestnut (Steve)"): C("", "plyhair_unarmed_idle", "ihead"),
 ("hair_short","dark brown (Dave)"): C("1e1921 3b2622 573b30", "dave_unarmed_idle", "ihead"),
 ("hair_short","auburn"):      C("5c222f 97442f ad722c", "civ_stand_1", "full"),
 ("hair_short","mid brown"):   C("2d1915 4d2f23 794a2a a37552", "civ_stand_3", "full"),
 ("hair_short","sandy"):       C("4d2f23 794a2a 8c5e2c a38848", "civ_stand_4", "full"),
 ("hair_short","grey-blue"):   C("22202e 312e46 42435e", "ped4_unarmed_idle", "ihead"),
 ("hair_ginger","ginger / straw"): C("5c222f 97442f ad722c b3ac5c", "bandit2_unarmed_idle", "ihead"),
 ("hair_crop","near black"):   C("1e1921 2b252f 403845", "gideon_unarmed_idle", "ihead"),
 ("hair_ring","brown"):        C("281122 46201d 5e3421", "ped3_death_4", "head"),
 ("shirt_open","olive"):       C("1e1921 363628 596343 798d4b", "bandit1_death_4", "torso"),
 ("shirt_open","charcoal"):    C("1e1921 332f3a 4e4a4e 757161", "bandit2_death_4", "torso"),
 ("shirt_open","teal blue"):   C("1e1921 1e323c 2c4266 26716d", "bandit4_death_4", "torso"),
 ("shirt_open","slate blue"):  C("171b26 302c37 324456 37536f", "truck_death_4", "torso"),
 ("hood_collar","bright teal"):C("2c4267 26716d 59ab90", "bandit4_unarmed_idle", "ihead"),
 ("hood_collar","slate grey"): C("1e1921 2b252f 352e3f 514c64", "merc_unarmed_idle", "ihead"),
 ("hood_collar","coyote brown"): C("1e1921 372f32 573e3b 7d6247", "gideon_unarmed_idle", "ihead"),
 ("tshirt","green, two tone"): C("0f4944 629860", "dj_death_2", "front"),
 ("tshirt","violet"):          C("1e1921 2f0f49 381a76", "ped4_death_4", "torso"),
 ("tshirt","maroon"):          C("4c0c21 751031", "chef_death_4", "torso"),
 ("tshirt","dark teal (Steve)"): C("1e1921 1e323c 2c4267 26716d", "player_death_4", "torso"),
 ("tshirt","navy (Sean)"):     C("19141c 232a40 373d54 4b5173", "sean_death_4", "torso"),
 ("tshirt","blue (Dave)"):     C("1a2467 2e3da6", "dave_death_headshot", "front"),
 ("tshirt","maroon (Pablo)"):  C("40122f 631023", "pablo_death_headshot", "front"),
 ("uniform_shirt","navy"):     C("1e1921 2b2f41 363b52", "police_death_4", "torso"),
 ("badge","silver + orange"):  C("9e9eb7 dedeeb ca5f22", "police_death_5", "chest"),
 ("tank_top","steel grey-blue"): C("354459 5a7482 9aafb9 dee6ea", "ped1_death_4", "torso"),
 ("biker_jacket","black, red panels"): C("1e1921 2a252d 352f38 3c0d12 5c161d 881f1f", "motor_death_6", "torso"),
 ("track_jacket","maroon, lilac stripes"): C("1e1921 490b37 8f0036 514666 8d7dad", "ped2_death_4", "torso"),
 ("suit_jacket","charcoal"):   C("1e1921 2a252d 352f38", "bodyg_death_4", "torso"),
 ("suit_jacket","blue charcoal"): C("1e1921 272734 353541", "ped3_death_4", "torso"),
 ("dress_shirt","white"):      C("222034 61617c 9d9db2 b2b2c5", "bodyg_death_5", "chest"),
 ("tie","royal blue"):         C("112969 213f8d", "bodyg_death_5", "chest"),
 ("casual_jacket","slate blue (Baldie)"): C("1a1a20 2c2b36 393845 474860 4e5473", "baldie_death", "torso_b"),
 ("casual_jacket","dark olive (Carpenter)"): C("161c14 22281f 2b3328 3b4634 4a623f", "tourist_sitting_idle", "full"),
 ("casual_jacket","grey (Dave)"): C("171b26 332f3a 4e4a4e 757161", "dave_death_headshot", "front"),
 ("casual_jacket","brown leather (Pablo)"): C("1e1921 432523 61362a 80513a", "pablo_death_headshot", "front"),
 ("casual_jacket","mauve grey (brother)"): C("1e1921 332f3a 465456 5f4957", "brother_ak_idle_breathe", "full"),
 ("casual_jacket","civilian grey"): C("1e1921 332f3a 4e4a4e 757161", "civ_stand_8", "full"),
 ("casual_jacket","civilian olive"): C("19211c 363628 596343 798d4b", "civ_sit_4", "full"),
 ("casual_jacket","civilian blue"): C("1e1921 1e323c 2c4267 26716d", "civ_sit_5", "full"),
 ("casual_jacket","civilian brown"): C("1e1921 43282e 73413c", "civ_sit_3", "full"),
 ("casual_jacket","civilian orange brown"): C("19211c 4f342f 8c5b3e b47538", "civ_stand_5", "full"),
 ("casual_jacket","civilian teal hoodie"): C("19211c 1e323c 2c5367 26716d 59ab90", "civ_stand_7", "full"),
 ("casual_jacket","civilian warm grey"): C("1e1921 332f3a 5f4957", "civ_stand_9", "full"),
 ("field_shirt","dark green"): C("1f2724 2a3228", "merc_death_4", "torso"),
 ("field_shirt","dark purple"):C("2a192e 382948", "gideon_death_4", "torso"),
 ("sleeve_cuffs","lilac white"): C("514c64 857fa1 a19cb5", "merc_death_4", "torso"),
 ("plate_carrier","slate grey"): C("1e1921 2b252f 352e3f 514c64", "merc_death_6", "torso"),
 ("plate_carrier","brown (coyote)"): C("1e1921 372f32 573e3b 7d6247", "gideon_death_6", "torso"),
 ("apron","white"):            C("5a7482 9aafb9 bbd3de", "chef_death_2", "front"),
 ("hospital_gown","pale blue"):C("51758c 6a7d91 7ea6c0 aab8c7", "gideon_hospital_bed", "bedhead"),
 ("gloves","grey black"):      C("1e1921 352e3f 514c64", "merc_death_5", "arm"),
 ("gloves","brown"):           C("1e1921 372f32 573e3b 7d6247", "gideon_death_5", "arm"),
 ("trousers","brown"):         C("1e1921 472e2e", "bandit1_death_4", "legs"),
 ("trousers","maroon"):        C("1e1921 541f2b 654739", "bandit3_death_4", "legs"),
 ("trousers","police navy"):   C("1e1921 2b2f41", "police_death_4", "legs"),
 ("trousers","black (chef)"):  C("1e1921 332e3d", "chef_death_4", "legs"),
 ("trousers","dark teal"):     C("1e1921 1e323c", "player_death_4", "legs"),
 ("trousers","dark grey (ped4)"): C("1e1921 332e3d", "ped4_death_4", "legs"),
 ("trousers","dark brown-grey (civilian)"): C("1e1921 472e2e 73413c", "civ_sit_1", "full"),
 ("trousers","grey (civilian)"): C("1e1921 332f3a 4e4a4e", "civ_sit_2", "full"),
 ("trousers","charcoal (Baldie)"): C("131316 1a1a20 232325 2c2b36", "baldie_death", "legs_b"),
 ("trousers","charcoal (Dave)"): C("080713 171b26 302c37", "dave_death_headshot", "full"),
 ("trousers","grey (Pablo)"):  C("1e1921 2f2933 332e3d 443f49", "pablo_death_headshot", "full"),
 ("jeans","mid blue"):         C("1d2239 2d334c 3d4a61", "motor_death_4", "legs"),
 ("combat_trousers","grey"):   C("1e1921 2b252f 352e3f 403845", "merc_death_4", "legs"),
 ("combat_trousers","brown"):  C("1e1921 2b252f 372f32", "gideon_death_4", "legs"),
 ("suit_trousers","charcoal"): C("1e1921 2a252d 352f38", "bodyg_death_4", "legs"),
 ("suit_trousers","blue charcoal"): C("1e1921 272734 353541", "ped3_death_4", "legs"),
 ("track_bottoms","maroon, lilac stripes"): C("1e1921 490b37 514666 8d7dad", "ped2_death_4", "legs"),
 ("shorts","black"):           C("141925 242b36", "dj_death_4", "legs"),
 ("shorts","navy"):            C("191632 252b47", "ped1_death_4", "legs"),
 ("socks","white"):            C("9aafb9 dee6ea", "ped1_death_3", "full"),
 ("belt","black"):             C("1e1921", "police_death_4", "legs"),
 ("boots","grey"):             C("1e1921 332f3a 4e4a4e 757161", "bandit1_death_4", "feet"),
 ("boots","brown"):            C("1e1921 472e2e 654739 956746", "bandit3_death_4", "feet"),
 ("boots","black"):            C("131316 232325 39393a", "police_death_4", "feet"),
 ("boots","dark brown"):       C("261611 3a2119 50352c", "motor_death_4", "feet"),
 ("boots","dark grey"):        C("1e1921 2b252f 403845", "merc_death_4", "feet"),
 ("boots","violet grey"):      C("2b1937 3b254a 4a3a5f", "ped4_death_4", "feet"),
 ("dress_shoes","dark brown"): C("261611 3a2119 50352c", "bodyg_death_4", "feet"),
 ("dress_shoes","tan brown"):  C("372222 6b3a24 ad5e1f", "ped3_death_4", "feet"),
 ("dress_shoes","black (story)"): C("131316 232325 39393a", "baldie_death", "tips"),
 ("sneakers","white-lilac"):   C("514666 8d7dad dcd7e6", "ped2_death_4", "feet"),
 ("sneakers","black"):         C("080713 242b36 384251", "dj_death_4", "feet"),
 ("kitchen_shoes","pale blue-grey"): C("354459 5a7482 9aafb9", "chef_death_4", "feet"),
}

# ---------------------------------------------------------------- CHARACTERS
# id, group, in-game name, plain name, [(item, colourway)], body{skin, hair, facial, build}, note
def W(s): return [tuple(x.split(":")) for x in s.split("|")]
def B(hair, facial="none visible", skin="standard", build="standard"): return dict(skin=skin, hair=hair, facial_hair=facial, build=build)

CHARS = [
 ("bandit1","goon","bandit1","Thug, bald, olive shirt",W("shirt_open:olive|trousers:brown|boots:grey"),B("bald"),""),
 ("bandit2","goon","bandit2","Thug, bobble beanie, charcoal shirt",W("hair_ginger:ginger / straw|shirt_open:charcoal|trousers:brown|boots:grey"),B("bald under the beanie"),""),
 ("bandit3","goon","bandit3","Masked thug",W("balaclava:olive grey|shirt_open:charcoal|trousers:maroon|boots:brown"),B("hidden"),""),
 ("bandit4","goon","bandit4","Thug, bald, teal jacket",W("shirt_open:teal blue|hood_collar:bright teal|trousers:maroon|boots:brown"),B("bald"),""),
 ("police","goon","police","Police officer",W("hair_short:dark brown|uniform_shirt:navy|badge:silver + orange|belt:black|trousers:police navy|boots:black"),B("short, dark brown"),"Death poses 6-8 reuse other characters' shoe colours (brown / grey)."),
 ("motor","goon","motor","Biker",W("hair_short:ginger brown|biker_jacket:black, red panels|jeans:mid blue|boots:dark brown"),B("short, ginger brown"),""),
 ("bodyg","goon","bodyg","Bodyguard",W("hair_short:mid brown (bodyguard)|earpiece:light grey|suit_jacket:charcoal|dress_shirt:white|tie:royal blue|suit_trousers:charcoal|dress_shoes:dark brown"),B("short, brown"),""),
 ("truck","goon","truck","Trucker",W("cap_brim:red|shirt_open:slate blue|trousers:brown|boots:grey"),B("hidden by cap; bald when it falls off"),""),
 ("merc","goon","merc","Mercenary",W("cap_brim:dark olive|field_shirt:dark green|sleeve_cuffs:lilac white|plate_carrier:slate grey|hood_collar:slate grey|gloves:grey black|combat_trousers:grey|boots:dark grey"),B("hidden by cap"),"Same model as Gideon's field kit, recoloured."),
 ("ped1","civilian","ped1 (shown as Civilian)","Man in red cap, tank top and shorts",W("cap_brim:dark red (knit look)|tank_top:steel grey-blue|shorts:navy|socks:white|sneakers:black"),B("brown, under cap"),""),
 ("ped2","civilian","ped2 (shown as Civilian)","Bald man in maroon tracksuit",W("track_jacket:maroon, lilac stripes|track_bottoms:maroon, lilac stripes|sneakers:white-lilac"),B("bald"),""),
 ("ped3","civilian","ped3 (shown as Civilian)","Balding man in a suit",W("hair_ring:brown|suit_jacket:blue charcoal|dress_shirt:white|suit_trousers:blue charcoal|dress_shoes:tan brown"),B("balding, brown ring"),"Possibly a red tie; blood covers the chest in every front view."),
 ("ped4","civilian","ped4 (shown as Civilian)","Man with grey-blue hair, violet shirt",W("hair_short:grey-blue|tshirt:violet|trousers:dark grey (ped4)|boots:violet grey"),B("grey-blue, swept (or a beanie)"),""),
 ("chef","civilian","chef ('cook' in the dumpster art)","Cook",W("chef_hat:white|tshirt:maroon|apron:white|trousers:black (chef)|kitchen_shoes:pale blue-grey"),B("hidden"),"Carries a kitchen knife (prop)."),
 ("dj","civilian","dj","DJ",W("cap_brim:blue, worn backwards|headphones:grey|tshirt:green, two tone|shorts:black|socks:white|sneakers:black"),B("brown, under cap"),""),

 ("steve_masked","player","Steve (sprite id 'player')","Steve, masked",W("balaclava:teal|tshirt:dark teal (Steve)|trousers:dark teal|boots:brown"),B("hidden"),"Player type 'steve' / 'steve_iv2'. No separate vest sprite; armour does not change the picture."),
 ("steve_unmasked","player","Steve (sprite id 'plyhair')","Steve, unmasked",W("hair_short:chestnut (Steve)|tshirt:dark teal (Steve)|trousers:dark teal|boots:brown"),B("short, chestnut brown","unknown"),"Only upright torso animations exist (walk, run, phone call, M4, P89); legs and boots are borrowed from 'player'. The prologue_balaclava script swaps this look to 'player'."),
 ("sean","player","Sean","Sean",W("hair_short:warm brown (Sean)|sunglasses:blue grey|tshirt:navy (Sean)|trousers:dark teal|boots:brown"),B("short, brown","none"),"Player type 'sean' / 'sean_iv2'."),
 ("gideon","player","Gideon","Gideon, field kit",W("hair_crop:near black|field_shirt:dark purple|sleeve_cuffs:lilac white|plate_carrier:brown (coyote)|hood_collar:coyote brown|gloves:brown|combat_trousers:brown|boots:dark grey"),B("very short, near black","none"),"Also a goon visual in the map editor."),
 ("gideon_hospital","player","Gideon (gideon_hospital_bed)","Gideon in hospital",W("bandage:white|hospital_gown:pale blue"),B("covered by bandage"),"Head and shoulders above a blanket; bed is part of the sprite."),

 ("baldie","story","Baldie","Baldie",W("casual_jacket:slate blue (Baldie)|trousers:charcoal (Baldie)|dress_shoes:black (story)"),B("bald","none visible","warm tan (own pixels, not the skin-tone system)","heavier / larger sprite"),"Portrait shows a tactical vest; the sprite reads as a jacket."),
 ("tourist","story","Carpenter (sprite id 'tourist')","Carpenter",W("cap_brim:yellow olive|glasses_round:gold / tortoise|casual_jacket:dark olive (Carpenter)|trousers:dark teal|boots:brown"),B("under cap","none visible"),"Name link: his portrait is used with speaker 'carpenter'. Portrait shows a grey T-shirt."),
 ("dave","story","dave","Dave: grey jacket, blue shirt",W("hair_short:dark brown (Dave)|casual_jacket:grey (Dave)|tshirt:blue (Dave)|trousers:charcoal (Dave)|dress_shoes:black (story)"),B("short, dark brown"),"Original-game story sprite."),
 ("pablo","story","pablo","Pablo: brown jacket, maroon shirt",W("beanie:dark grey|casual_jacket:brown leather (Pablo)|tshirt:maroon (Pablo)|trousers:grey (Pablo)|dress_shoes:black (story)"),B("dark grey (beanie or hair)"),"Original-game story sprite."),
 ("brother","story","brother","'brother': armed man in moss-green cap",W("cap_brim:moss green (no visible brim)|casual_jacket:mauve grey (brother)"),B("hidden (or blond hair)"),"Only AK animations, seen from above: legs and feet are never drawn."),
]

# seated / standing background civilians (torso only, one look each)
def CIV(i, name, items, hair, note=""): CHARS.append((i,"background civilian",i,name,W(items),B(hair),note))
CIV("civ_sit_1","Seated man, teal beanie, grey jacket","beanie:dark teal|casual_jacket:civilian grey|trousers:dark brown-grey (civilian)|boots:brown","under beanie")
CIV("civ_sit_2","Seated bald man, brown jacket","casual_jacket:civilian brown|trousers:grey (civilian)|boots:brown","bald")
CIV("civ_sit_3","Man reading a paper, brown hair","hair_short:mid brown|casual_jacket:civilian brown|boots:brown","short, mid brown","Newspaper covers the legs.")
CIV("civ_sit_4","Man reading a paper, sandy hair","hair_short:sandy|casual_jacket:civilian olive|boots:brown","short, sandy","Newspaper covers the legs.")
CIV("civ_sit_5","Bald man reading a paper, blue jacket","casual_jacket:civilian blue|boots:brown","bald","Newspaper covers the legs.")
CIV("civ_stand_1","Standing man, auburn hair, grey jacket","hair_short:auburn|casual_jacket:civilian grey","short, auburn")
CIV("civ_stand_2","Standing man, bobble beanie, olive jacket","hair_ginger:ginger / straw|casual_jacket:civilian olive","under the beanie")
CIV("civ_stand_3","Standing man, brown hair, teal hoodie","hair_short:mid brown|casual_jacket:civilian teal hoodie|hood_collar:bright teal","short, mid brown")
CIV("civ_stand_4","Standing man, sandy hair, grey jacket","hair_short:sandy|casual_jacket:civilian grey","short, sandy")
CIV("civ_stand_5","Standing bald man, orange-brown jacket","casual_jacket:civilian orange brown","bald")
CIV("civ_stand_6","Standing man, grey cap, olive jacket","cap_brim:light grey|casual_jacket:civilian olive","under cap")
CIV("civ_stand_7","Standing bald man, teal hoodie","casual_jacket:civilian teal hoodie|hood_collar:bright teal","bald")
CIV("civ_stand_8","Standing bald man, grey jacket","casual_jacket:civilian grey","bald")
CIV("civ_stand_9","Standing man, sandy hair, warm grey jacket","hair_short:sandy|casual_jacket:civilian warm grey","sandy")
CIV("civ_stand_10","Standing man, brown hair, grey jacket","hair_short:mid brown|casual_jacket:civilian grey","short, mid brown")

# sprite prefix (or animation) behind each character id
PREFIX = {"steve_masked":"player","steve_unmasked":"plyhair","gideon_hospital":"gideon_hospital_bed"}
# pictures shown per character: animation names (missing ones are skipped); frame = last for deaths, first otherwise
SHOTS = ["{p}_unarmed_idle","{p}_death_4","{p}_death_6","{p}_death_3","{p}_death_5","{p}_death_2"]
EXTRA_SHOTS = {
 "steve_masked":["player_painkillers_prone_idle","player_m4_walk"],
 "steve_unmasked":["plyhair_unarmed_walk","plyhair_phone_idle","plyhair_m4_walk","plyhair_unarmed_run"],
 "sean":["sean_painkillers_prone_idle","sean_m4_walk"],
 "gideon":["gideon_painkillers_prone_idle","gideon_m4_walk"],
 "gideon_hospital":["gideon_hospital_bed"],
 "merc":["merc_idle_sit_breathe"], "chef":["chef_prep_food"], "dj":["dj_idle_sit_breathe"], "ped1":["ped1_dance_1"],
 "baldie":["baldie_death","baldie_laying_idle","baldie_pistol_idle","baldie_unarmed_walk"],
 "tourist":["tourist_sitting_idle","tourist_sitting_get_up"],
 "dave":["dave_death_headshot","dave_unarmed_walk","dave_gesture_scared_idle"],
 "pablo":["pablo_death_headshot","pablo_gesture_scared_idle"],
 "brother":["brother_ak_idle_breathe","brother_ak_interact"],
}
PORTRAITS = {"baldie":["portrait_prologue_baldie"],"tourist":["portrait_prologue_tourist"],
 "gideon":["portrait_prologue_gideon1","portrait_prologue_gideon2","portrait_prologue_gideon3"]}

# built in 3D for anyone to switch on; a "skip" verdict on these was about the portraits only
OPTIONAL = ("beard", "moustache")

# looks that exist only as painted art, not as a game sprite
ART = [
 ("Gideon, portrait 1", "bs_portraits", "portrait_prologue_gideon1", "Bloodied, bare head, grey T-shirt."),
 ("Gideon, portrait 2", "bs_portraits", "portrait_prologue_gideon2", "Head bandaged over one eye, grey T-shirt."),
 ("Gideon, portrait 3", "bs_portraits", "portrait_prologue_gideon3", "Bandage, olive-green tactical vest."),
 ("Gideon, main menu art", "bs_main_menu", "art_iv3b_menu_low_foreground", "Bandage, grey-blue long-sleeve top, olive chest rig with pouches, fingerless gloves, jeans, holster."),
 ("Cover art operator (not named; Steve is a 40% guess)", "bs_main_menu", "iv3_header_capsule", "Tan-olive balaclava or hood with night-vision goggles, dark gloves, suppressed pistol. No in-game sprite of this outfit exists."),
]

# registered by the game but with no sprites in this install
NO_SPRITES = [
 ("mole / mole_iv3", "registered visual (legs of bandit1); no frames in any sheet"),
 ("dad", "registered visual (legs of bandit1); selectable for followers; no frames"),
 ("callosus", "registered visual with its own experience level and Desert Eagle animations; no frames"),
 ("mike", "registered visual (legs of bandit1); no frames"),
]
