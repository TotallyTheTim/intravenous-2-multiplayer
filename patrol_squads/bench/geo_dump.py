"""Lua snippets for the in-game geometry + sprite dump (used by export_maps.py --geo).

HOOK runs once in the menu, before any map loads: it wraps the sprite-batch container methods so every sprite slot's
last quad/transform/colour is recorded per batch. GEO runs in the level and writes squad_geo_<map>.json:
  bodies:  every Box2D body (type, class of its owner, fixtures with world-space shape, filter data, sensor flag)
  batches: every recorded sprite batch (image path, depth, updates count) with its live slots
Game data: never ship/commit the output.
"""

HOOK = r'''local G = COOP.native.G local sbc = G.spriteBatchController
if COOP._sbHooked then return end
local any for _, c in pairs(sbc.spriteBatches) do any = c break end
local M = getmetatable(any).__index
local rec = setmetatable({}, { __mode = "k" }) COOP._sbRec = rec
local function slots(c) local s = rec[c] if not s then s = { n = 0 } rec[c] = s end return s end
local function put(c, id, q, x, y, r, sx, sy, ox, oy)
  if not id then return end
  local s = slots(c) s.n = s.n + 1
  local e = s[id] or {} s[id] = e
  if q and q.getViewport then e.qx, e.qy, e.qw, e.qh = q:getViewport() e.q = true else e.q = false end
  e.x, e.y, e.r, e.sx, e.sy, e.ox, e.oy = x or 0, y or 0, r or 0, sx or 1, sy or sx or 1, ox or 0, oy or 0
  e.cr, e.cg, e.cb, e.ca = c.r, c.g, c.b, c.a
end
local function wrap(name, f) local o = M[name] if o then M[name] = function(...) f(...) return o(...) end end end
wrap("updateSprite", put) wrap("updateSpriteInstant", put)
local function drop(c, id) if id and rec[c] then rec[c][id] = nil end end
wrap("deallocateSlot", drop) wrap("deallocateSlotFast", drop) wrap("deallocateSlotInstant", drop) wrap("hideSprite", drop)
wrap("resetContainer", function(c) rec[c] = nil end)
COOP._sbHooked = true'''

GEO = r'''local G = COOP.native.G local w = G.game.worldObject local sbc = G.spriteBatchController
local function enc(v)
  local t = type(v)
  if t == "number" then return string.format("%.6g", v) elseif t == "string" then return string.format("%q", v)
  elseif t == "boolean" then return tostring(v) elseif t == "nil" then return "null" end
  local n = #v
  if n > 0 or next(v) == nil then local o = {} for i = 1, n do o[i] = enc(v[i]) end return "[" .. table.concat(o, ",") .. "]" end
  local o = {} for k, x in pairs(v) do o[#o + 1] = string.format("%q", tostring(k)) .. ":" .. enc(x) end return "{" .. table.concat(o, ",") .. "}"
end
local bodies = {}
for _, b in ipairs(w.boxWorld:getBodies()) do
  local u = b:getUserData() local fx = {}
  if not u then local f1 = b:getFixtures()[1] u = f1 and f1:getUserData() end
  for _, f in ipairs(b:getFixtures()) do
    local s = f:getShape() local st = s:getType() local e = { t = st, sensor = f:isSensor() }
    e.cat, e.mask, e.group = f:getFilterData()
    e.fr, e.rest, e.dens = f:getFriction(), f:getRestitution(), f:getDensity()
    if st == "circle" then local cx, cy = s:getPoint() e.x, e.y = b:getWorldPoint(cx, cy) e.rad = s:getRadius()
    elseif st == "polygon" or st == "edge" or st == "chain" then e.pts = { b:getWorldPoints(s:getPoints()) } end
    -- sight height (Tim 2026-11-25: what goons see over): the fixture's own object (wall pieces) or the body's
    local fu = f:getUserData() if type(fu) ~= "table" then fu = u end
    if type(fu) == "table" then
      local ok, h = pcall(function() return fu.wallHeight or (fu.getVirtualHeight and fu:getVirtualHeight()) end)
      e.vh = ok and tonumber(h) or nil
      e.obst = fu.OBSTACLE and true or false
      e.wcls = fu.wall and tostring(fu.wall.name) or nil
    end
    fx[#fx + 1] = e
  end
  local x, y = b:getPosition()
  bodies[#bodies + 1] = { type = b:getType(), x = x, y = y, a = b:getAngle(), cls = type(u) == "table" and tostring(u.class) or nil,
    id = type(u) == "table" and u.getID and tostring(u:getID()) or nil, damp = b:getLinearDamping(), mass = b:getMass(), fixed = b:isFixedRotation(), fx = fx }
end
local names = {} for k, img in pairs(G.cache.cachedTextures or {}) do names[img] = k end
local batches = {}
for id, c in pairs(sbc.spriteBatches) do
  local s = COOP._sbRec and COOP._sbRec[c]
  if s then
    local list = {}
    for slot, e in pairs(s) do if slot ~= "n" and e.q ~= nil then
      list[#list + 1] = { slot, e.q and e.qx or -1, e.qy or 0, e.qw or 0, e.qh or 0, e.x, e.y, e.r, e.sx, e.sy, e.ox, e.oy, e.cr or 255, e.cg or 255, e.cb or 255, e.ca or 255 } end end
    local tex = c.spriteBatch:getTexture() local iw, ih = tex:getDimensions()
    batches[#batches + 1] = { id = tostring(id), image = type(c.image) == "string" and c.image or names[tex], iw = iw, ih = ih, depth = c.depth,
      hint = c.usageHint, updates = s.n, visible = c.visible ~= false, slots = list }
  end
end
-- props are only pushed to their sprite batch while on screen: read every object's prop list directly
local props = {}
for _, o in ipairs(w:getObjects()) do
  if o.propSpritesList then for _, p in ipairs(o.propSpritesList) do
    local c = p.container local ok, px, py = pcall(o.getPropPosition, o, p)
    if c and ok and p.quad and p.quad.getViewport then
      local tex = c.spriteBatch and c.spriteBatch:getTexture()
      local qx, qy, qw, qh = p.quad:getViewport()
      local cl = p.propColor or p.propClr local cr, cg, cb, ca = 1, 1, 1, 1
      if cl and cl.unpack then cr, cg, cb, ca = cl:unpack() end
      props[#props + 1] = { type(c.image) == "string" and c.image or names[tex] or "?", c.depth or 0, qx, qy, qw, qh,
        px + (p.x or 0), py + (p.y or 0), p.rotation or 0, p.scaleX or 1, p.scaleY or p.scaleX or 1, p.offsetX or 0, p.offsetY or 0,
        cr, cg, cb, ca or 1, tostring(o.class) }
    end
  end end
end
-- generic objects (furniture) also only fill their sprite slot on screen: take their own draw data
for _, o in ipairs(w:getObjects()) do
  if o.quadObj and o.spriteBatch and o.getDrawPosition then
    local ok, x, y, ww, hh, r = pcall(o.getDrawPosition, o)
    if ok and x then
      local c = o.spriteBatch local tex = c.spriteBatch and c.spriteBatch:getTexture()
      local qx, qy, qw, qh = o.quadObj:getViewport()
      local sx, sy = 1, 1 if o.getScale then sx, sy = o:getScale() end
      local cr, cg, cb, ca = 1, 1, 1, 1 if o.getDrawColor then cr, cg, cb, ca = o:getDrawColor() end
      props[#props + 1] = { type(c.image) == "string" and c.image or names[tex] or "?", c.depth or 0, qx, qy, qw, qh,
        math.floor(x + 0.5), math.floor(y + 0.5), r or 0, sx or 1, sy or 1, math.floor(ww * 0.5 + 0.5), math.floor(hh * 0.5 + 0.5),
        cr, cg, cb, (ca or 1) * (o.alpha or 1), tostring(o.class) }
    end
  end
end
-- floors + walls are only drawn for visible tiles: replay the renderer for every tile and record what it would draw
local tiles, tr, tg = {}, w.tileRenderer, w.floorTileGrid
local function rec(kind) return function(self, tid, prev, idx, x, y, r, q, data, ox, oy)
  local c = self.spriteBatches and self.spriteBatches[tid]
  local img = c and (type(c.image) == "string" and c.image or (c.spriteBatch and names[c.spriteBatch:getTexture()]))
  local qx, qy, qw, qh = -1, 0, 0, 0 if q and q.getViewport then qx, qy, qw, qh = q:getViewport() end
  tiles[#tiles + 1] = { kind, x or 0, y or 0, r or 0, ox or 0, oy or 0, qx, qy, qw, qh, img or "?" }
end end
local terr
if tr and tg then
  local cols = { { tr.mainCollection, "f" }, { tr.wallCollection, "w" } }
  for _, p in ipairs(cols) do local c, k = p[1], p[2] local o = c.applySprite
    c.applySprite = function(self, ...) rec(k)(self, ...) return o(self, ...) end end
  local ok, e = pcall(function()
    for y = 1, tg.gridHeight do for x = 1, tg.gridWidth do local i = tg:getTileIndex(x, y)
      tr:onTileBecomeInvisible(i) tr:onTileBecomeVisible(x, y, i) end end end)
  terr = not ok and tostring(e) or nil
  for _, p in ipairs(cols) do p[1].applySprite = nil end
end
G.love.filesystem.write("squad_geo_" .. w.mapID .. ".json", enc({ map = w.mapID, meter = G.love.physics.getMeter(), bodies = bodies, batches = batches, props = props, tiles = tiles, tileErr = terr, gw = tg and tg.gridWidth, gh = tg and tg.gridHeight }))'''
