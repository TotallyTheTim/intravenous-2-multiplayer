"""Reload cover (files/tactics.lua, buddy teams) in the game-faithful sim: the real combat.handleReloading /
onCoverSearchFinished / applyFireCooldown hooks and afterUpdate on two sim goons grouped as buddies, with stand-in
weapons (mag, reload time) and a stand-in enemy. Each check is one rule from tactics.lua's header:
  one reload at a time (a top-up waits while the buddy reloads; an empty mag always reloads), staggered early reloads,
  buddies cover a reloader (hold, slower aimed fire, suppress the last spot), a reloader seeks cover only at medium
  range and only cover it can reach in its reload time, in cover with nobody in sight: top up.
Run: py -3.12 bench/gsim/reload_test.py      (no game needed)
"""
import pathlib
import sys

HERE = pathlib.Path(__file__).parent
sys.path.insert(0, str(HERE))

from sim import Sim  # noqa: E402

LUA = r'''
local T = SIM.tactics
local COMBAT = npcStates.registeredByID.goon_combat
local A, B = SIM.byId.ra, SIM.byId.rb
local results = {}

-- a stand-in weapon: mag / size, reload() starts a reload of `time` s (getWeaponBlock), rangeMin for the cover rule
local function W(mag, size, time, rangeMin)
  local w = { mag = mag, size = size or 30, rel = false, block = 0, time = time or 1.7, rangeMin = rangeMin or 1000 }
  function w:getMag() return self.mag end
  function w:getMagSize() return self.size end
  function w:getAlmostFullMagSize() return math.floor(self.size * 0.8) end
  function w:isReloading() return self.rel end
  function w:reload() self.rel, self.block = true, self.time end
  function w:getWeaponBlock() return self.block end
  return w
end

local enemy = { x = 0, y = 0 }
function enemy:getPos() return self.x, self.y end
function enemy:getCenter() return self.x, self.y end

-- both goons: a fresh state (no reload / cover flags), weapons given, the enemy `d` px east of A, hunch `hunchAge` s old
local function setup(wa, wb, d, hunchAge, inSight)
  for _, g in ipairs({ A, B }) do
    g._buddyCoverUntil, g._buddyCoverSought, g._buddyCoverBudget, g._buddyCoverSearched = nil, nil, nil, nil
    g._buddyPreTry, g._buddyPreCover = nil, nil
    g._buddies = { A, B }
    g.state.id, g.state.goingToCover, g.state.searchingCover = "goon_combat", false, false
    g.getCoverPoint = function() return nil end
  end
  A.weapon, B.weapon = wa, wb
  A.getWeapon = function() return A.weapon end
  B.getWeapon = function() return B.weapon end
  local ax, ay = A:getCenter()
  enemy.x, enemy.y = ax + (d or 300), ay
  for _, g in ipairs({ A, B }) do
    g.getBestEnemy = function() return enemy end
    g.getEnemyInSight = function() return inSight and enemy or nil end
    g.getBestHunch = function() return enemy.x, enemy.y end
    g.getBestHunchTime = function() return hunchAge or 0 end
  end
  T.REGROUP_HOLD = true
end

local function check(name, f)
  local ok, err = pcall(f)
  results[#results + 1] = (ok and "PASS " or "FAIL ") .. name .. (ok and "" or (": " .. tostring(err)))
end

-- (buddiesOf regroups every REGROUP s from positions; the two stand 60 px apart and see each other: they pair)

check("top-up waits while the buddy reloads", function()
  setup(W(10), W(5), 300, 6) -- hunch 6 s old: the game would top up below 80 %
  B.weapon:reload()
  local r = A.state:handleReloading(A.weapon)
  assert(r == true, "handleReloading should say keep firing, got " .. tostring(r))
  assert(not A.weapon:isReloading(), "A started a reload while B reloads")
end)

check("an empty mag always reloads, even while the buddy reloads", function()
  setup(W(0), W(5), 300, 0)
  B.weapon:reload()
  A.state:handleReloading(A.weapon)
  assert(A.weapon:isReloading(), "A with 0 rounds didn't reload")
end)

check("staggered: under half a mag, reload early while the buddy has more", function()
  setup(W(12), W(25), 300, 0) -- fighting (fresh hunch): the game alone would keep firing
  A.state:handleReloading(A.weapon)
  assert(A.weapon:isReloading(), "A at 12/30 with B at 25/30 didn't reload early")
end)

check("no early reload when the buddy is low too", function()
  setup(W(12), W(14), 300, 0)
  A.state:handleReloading(A.weapon)
  assert(not A.weapon:isReloading(), "both under half: A reloaded early anyway (they'd run dry together)")
end)

check("no early reload above half a mag", function()
  setup(W(20), W(25), 300, 0)
  A.state:handleReloading(A.weapon)
  assert(not A.weapon:isReloading(), "A at 20/30 reloaded early")
end)

check("a reload puts the buddy on cover duty for the reload's length", function()
  setup(W(0), W(25, 30, 1.7), 300, 0)
  A.state:handleReloading(A.weapon)
  local left = (B._buddyCoverUntil or 0) - game.levelTime
  assert(left >= 1.6 and left <= 1.8, string.format("B covers for %.2f s, want ~1.7", left))
  assert(not A._buddyCoverUntil or A._buddyCoverUntil <= game.levelTime, "the reloader covers himself")
end)

check("covering fire is slower (shot spacing doubled)", function()
  setup(W(25), W(25), 300, 0)
  local st = B.state
  st.weaponFireCfg = st.weaponFireCfg or { distanceStart = 100, distanceFinish = 500, min = 0.2, max = 0.6 }
  st.fireCooldown = 0
  local ok0, e0 = pcall(COMBAT.applyFireCooldown, st, enemy.x, enemy.y)
  local plain = st.fireCooldown or 0
  B._buddyCoverUntil = game.levelTime + 2
  st.fireCooldown = 0
  pcall(COMBAT.applyFireCooldown, st, enemy.x, enemy.y)
  local covered = st.fireCooldown or 0
  assert(ok0 and plain > 0, "applyFireCooldown didn't set a cooldown in the sim (can't test): " .. tostring(plain) .. " " .. tostring(e0))
  assert(math.abs(covered - 2 * plain) < 1e-6, string.format("cooldown %.3f covering vs %.3f plain, want x2", covered, plain))
end)

-- the reloader's cover choice (afterUpdate): d px to the enemy, AK-ish (reload 1.7 s, rangeMin 1000)
local function seekCount(d, mag, time, rangeMin)
  setup(W(mag or 0, 30, time or 1.7, rangeMin or 1000), W(25), d, 0)
  A.weapon:reload()
  local n = 0
  A.state.handleCoverSearch = function() n = n + 1 end
  T.afterUpdate(A.state, 1 / 60)
  T.afterUpdate(A.state, 1 / 60) -- (one search per reload, however many frames)
  return n, A._buddyCoverBudget
end

check("close in (100 px): reload on the spot, no cover run", function()
  local n = seekCount(100)
  assert(n == 0, "searched for cover " .. n .. "x at 100 px")
end)

check("medium range (350 px): one cover search, budget ~ reload time at run speed", function()
  local n, budget = seekCount(350)
  assert(n == 1, "cover searches at 350 px: " .. n .. ", want 1")
  assert(budget and budget >= 150 and budget <= 175, "budget " .. tostring(budget) .. " px, want ~163 (80 px/s x 1.7 s x 1.2)")
end)

check("far with a rifle (950 px): reload in the open", function()
  local n = seekCount(950)
  assert(n == 0, "searched for cover " .. n .. "x at 950 px with a rifle")
end)

check("far with an SMG (rangeMin 500) past its reach (950 px): reload in the open", function()
  local n = seekCount(950, 0, 1.7, 500)
  assert(n == 0, "searched for cover " .. n .. "x")
end)

check("a cover point beyond the budget is turned down", function()
  setup(W(0), W(25), 350, 0)
  T.COVER_LOS = false -- (this check is the budget alone)
  A._buddyCoverBudget = 100
  local ax, ay = A:getCenter()
  local far = { getCenter = function() return ax + 160, ay end }
  local r = COMBAT.onCoverSearchFinished(A.state, far)
  assert(r == false, "a cover point 160 px away was taken with a 100 px budget")
  assert(A.state.searchingCover == false, "still searching after turning it down")
  T.COVER_LOS = true
end)

-- a floor spot within r px of A that the enemy can't see (nil if none)
local function hiddenSpot(r)
  local ax, ay = A:getCenter()
  local best, bd
  for dy = -r, r, 8 do for dx = -r, r, 8 do
    local px, py = ax + dx, ay + dy
    local i = A.grid:worldToIndex(px, py)
    local v = i and game.worldObject:getPFGridValue(i)
    local d = math.sqrt(dx * dx + dy * dy)
    if v and (v == 0 or v == 1) and d <= r and T.sightBlocked(enemy.x, enemy.y, px, py, true) and (not bd or d < bd) then best, bd = { px, py }, d end
  end end
  return best
end

check("a cover point the enemy can see is turned down", function()
  setup(W(0), W(25), 350, 0)
  A._buddyCoverBudget = 200
  local ax, ay = A:getCenter()
  local seen = { getCenter = function() return ax + 40, ay end } -- (out in the open street, the enemy 310 px from it)
  assert(not T.sightBlocked(enemy.x, enemy.y, ax + 40, ay), "test setup: the spot should be in sight")
  local r = COMBAT.onCoverSearchFinished(A.state, seen)
  assert(r == false, "a cover point in the enemy's sight was taken")
end)

check("a cover point within the budget and out of sight goes to the game", function()
  setup(W(0), W(25), 350, 0)
  A._buddyCoverBudget = 200
  local h = hiddenSpot(190)
  assert(h, "test setup: no spot out of the enemy's sight within 190 px")
  local near = { getCenter = function() return h[1], h[2] end }
  -- (handed on = the budget is used up and the game's own cover code runs: in the sim it then fails on the stand-in
  -- point, which is fine - the hook let it through)
  local ok, err = pcall(COMBAT.onCoverSearchFinished, A.state, near)
  assert(A._buddyCoverBudget == nil, "budget still set: the hook didn't take the point")
  assert(ok or tostring(err):find("coverPoint"), "the hook stopped it: " .. tostring(err))
end)

check("reload done: the cover flags clear (next reload decides again)", function()
  seekCount(350)
  A.weapon.rel = false
  T.afterUpdate(A.state, 1 / 60)
  assert(not A._buddyCoverSought and not A._buddyCoverBudget and not A._buddyCoverSearched, "flags left set after the reload")
end)

check("the covering buddy suppresses the last spot when the enemy is out of sight", function()
  setup(W(0), W(25), 300, 1, false) -- hunch 1 s old, not in sight
  B._buddyCoverUntil = game.levelTime + 2
  local n = 0
  B.state.handleWeaponSuppression = function() n = n + 1 end
  T.afterUpdate(B.state, 1 / 60)
  assert(n == 1, "suppressed " .. n .. "x, want 1")
end)

check("no suppressing an old spot (hunch over 4 s)", function()
  setup(W(0), W(25), 300, 6, false)
  B._buddyCoverUntil = game.levelTime + 2
  local n = 0
  B.state.handleWeaponSuppression = function() n = n + 1 end
  T.afterUpdate(B.state, 1 / 60)
  assert(n == 0, "suppressed a 6 s old spot")
end)

check("in cover, nobody in sight, mag under 80 %: top up (buddy not reloading)", function()
  setup(W(20), W(25), 300, 0, false)
  A.state.id = "goon_combat_cover"
  A.state:handleReloading(A.weapon)
  assert(A.weapon:isReloading(), "A in cover at 20/30 didn't top up")
end)

check("in cover top-up waits while the buddy reloads", function()
  setup(W(20), W(25), 300, 0, false)
  A.state.id = "goon_combat_cover"
  B.weapon:reload()
  A.state:handleReloading(A.weapon)
  assert(not A.weapon:isReloading(), "A topped up while B reloads")
end)

-- walking to cover before the mag is empty (medium range, a buddy covering)
local function preCount(d, magA, wb, buddyPre)
  setup(W(magA), wb or W(28), d, 0, true)
  A._buddyPreCover, B._buddyPreCover = nil, buddyPre
  local n = 0
  A.state.handleCoverSearch = function() n = n + 1 end
  T.afterUpdate(A.state, 1 / 60)
  T.afterUpdate(A.state, 1 / 60)
  return n
end

check("medium range, mag at 60 %, buddy firing: walks to cover (once), 240 px of walk", function()
  local n = preCount(350, 16)
  assert(n == 1, "cover searches: " .. n .. ", want 1")
  assert(A._buddyPreCover and A._buddyCoverBudget == 240, "pre-cover flag / budget: " .. tostring(A._buddyPreCover) .. " / " .. tostring(A._buddyCoverBudget))
end)

check("no cover found: reloads where he is after 0.5 s (no shooting dry in the open)", function()
  preCount(350, 16)
  local t0 = game.levelTime
  game.levelTime = t0 + 0.6
  A.state:handleReloading(A.weapon)
  game.levelTime = t0
  assert(A.weapon:isReloading(), "still not reloading with no cover to walk to")
end)

check("walk to cover stalls: reloads anyway after 3 s", function()
  preCount(350, 16)
  A.state.goingToCover = true
  local t0 = game.levelTime
  game.levelTime = t0 + 3.1
  A.state:handleReloading(A.weapon)
  game.levelTime = t0
  A.state.goingToCover = nil
  assert(A.weapon:isReloading(), "still walking, not reloading, after 3 s")
end)

check("both low (6/30 and 10/30), nobody reloading: reloads now, not at 0", function()
  setup(W(6), W(10), 350, 0, true)
  A.state:handleReloading(A.weapon)
  assert(A.weapon:isReloading(), "kept shooting at 6/30 with nobody reloading")
end)

check("low but the buddy reloads: keeps firing", function()
  local wb = W(10) setup(W(6), wb, 350, 0, true) wb:reload()
  A.state:handleReloading(A.weapon)
  assert(not A.weapon:isReloading(), "both reloading at once")
end)

check("no walk to cover above 60 %", function()
  assert(preCount(350, 20) == 0, "walked at 20/30")
end)

check("no walk to cover close in (100 px)", function()
  assert(preCount(100, 16) == 0, "walked at 100 px")
end)

check("no walk while the buddy reloads", function()
  local wb = W(5) wb:reload()
  assert(preCount(350, 16, wb) == 0, "walked with nobody covering")
end)

check("no walk while the buddy walks to cover himself", function()
  assert(preCount(350, 16, nil, true) == 0, "both walked to cover at once")
end)

check("on the way, out of the enemy's sight: reloads", function()
  setup(W(16), W(28), 350, 0, false)
  A._buddyPreCover, A._buddyPreTry, A.state.goingToCover = true, game.levelTime + 2, true -- (just set off)
  A.state:handleReloading(A.weapon)
  assert(A.weapon:isReloading(), "out of sight on his way to cover and didn't reload")
end)

check("on the way, still in sight under half a mag: no early reload in the open", function()
  setup(W(14), W(28), 350, 0, true)
  A._buddyPreCover, A._buddyPreTry, A.state.goingToCover = true, game.levelTime + 2, true -- (just set off)
  A.state:handleReloading(A.weapon)
  assert(not A.weapon:isReloading(), "reloaded in the open on his way to cover")
end)

return table.concat(results, "\n")
'''


def main():
    s = Sim("iv1_3", tactics=True)
    s.weapons = {}
    s.add("ra", 2100, 2570, 0, 80)  # the street (start_route), open floor
    s.add("rb", 2100, 2614, 0, 80)
    for _ in range(3):
        s.step()
    out = s.L.run(LUA).decode()
    print(out)
    fails = [l for l in out.splitlines() if l.startswith("FAIL")]
    print(f"\n{len(out.splitlines()) - len(fails)}/{len(out.splitlines())} pass")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
