-- Knockback by the shot's base damage (the game's weapon data, before any multiplier; pellets of one shot added up).
-- Only the drawn bodies move: nothing here changes the game's damage or AI.
local N = {}
-- id = {base damage of one pellet, pellets in one shot}
N.WEAPONS = {
	ak107 = {45, 1}, ak47 = {55, 1}, an94 = {45, 1}, ar15 = {45, 1}, asval = {52, 1}, auto5 = {6, 18}, cutscene_mk23 = {44, 1},
	deagle = {86, 1}, famas = {46, 1}, fiveseven = {30, 1}, g36c = {44, 1}, glock18 = {31, 1}, glock20 = {43, 1}, hk417 = {60, 1},
	hs2000 = {36, 1}, m1014 = {13, 10}, m1911 = {39, 1}, mac10 = {42, 1}, mini_uzi = {32, 1}, mk4 = {27, 1}, mp5 = {35, 1},
	mp5sd = {30, 1}, mp7 = {28, 1}, multilauncher = {40, 1}, p320 = {32, 1}, p89 = {32, 1}, r700 = {65, 1}, remington_870 = {13, 10},
	revolver = {72, 1}, saiga12k = {12, 10}, sawn_off_shotgun = {12, 10}, scorpionevo3 = {34, 1}, sf19 = {32, 1}, sw457s = {37, 1},
	ump40 = {38, 1}, usp = {41, 1}, vector = {43, 1}, vp9 = {35, 1},
}
-- one bullet's base damage and the most a whole shot can do; ammo = the loaded ammo type's id
function N.base(id, ammo, fallback)
	local w = N.WEAPONS[id]
	if not w then
		local d = fallback or 30
		return d, d
	end
	if ammo == "12GS" then return w[1] * 10, w[1] * 10 end            -- a slug is one round of ten pellets' worth
	return w[1], w[1] * w[2]
end
-- what one round (one pellet) leaves in a body, in game pixels a second. Not the damage: a fast rifle round mostly
-- goes on through, a pistol round is slow and light; a full load of buckshot up close adds up to a real throw, and at
-- range fewer pellets arrive, so less of one
local STAYS = {pistol = 6, smg = 5, rifle = 9, heavy = 14, buck = 11, slug = 90}
local HEAVY = {deagle = true, revolver = true, r700 = true, hk417 = true}
local RIFLE = {ak107 = true, ak47 = true, an94 = true, ar15 = true, asval = true, famas = true, g36c = true}
local SMG = {mac10 = true, mini_uzi = true, mp5 = true, mp5sd = true, mp7 = true, scorpionevo3 = true, ump40 = true, vector = true}
function N.momentum(id, ammo)
	local w = N.WEAPONS[id]
	if w and w[2] > 1 then
		if ammo == "12GS" then return STAYS.slug end
		return STAYS.buck * 10 / w[2]                -- ten or eighteen pellets, the same load
	end
	return STAYS[HEAVY[id] and "heavy" or RIFLE[id] and "rifle" or SMG[id] and "smg" or "pistol"]
end
return N
