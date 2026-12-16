import os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
def sub(f, a, b):
    s = open(f, 'rb').read().decode('utf8')
    nl = '\r\n' if '\r\n' in s else '\n'
    a, b = a.replace('\n', nl), b.replace('\n', nl)
    assert s.count(a) == 1, (a, s.count(a))
    open(f, 'wb').write(s.replace(a, b).encode('utf8'))

code = '''---------------------------------------------------------------------------------------------- corpse on corpse
-- A settled body (or an older one still falling) is a support: balls at its joints and along its trunk and thighs.
-- Once per update a moving body raises the floor under each of its points to the top of what lies there.
local bodies, serial = setmetatable({}, {__mode = "k"}), 0
local clock = (love and love.timer and love.timer.getTime) or os.clock
local window, spent = 0, 0
local BUDGET, REACH, NEAR = 0.002, 60, 8       -- seconds per 1/60 s, px between middles, bodies looked at
local MIDS = {{"pelvis", "chest"}, {"chest", "neck"}, {"hipL", "knL"}, {"hipR", "knR"}}

local function balls(o)
	if o.cache then return o.cache end
	local c, x, y, n = {}, 0, 0, 0
	local function ball(px, py, pz, r) c[n + 1], c[n + 2], c[n + 3], c[n + 4], n = px, py, pz, r, n + 4 end
	for name, p in pairs(o.p) do ball(p[1], p[2], p[3], RADIUS[name] or 1.3) end
	for _, m in ipairs(MIDS) do
		local a, b = o.p[m[1]], o.p[m[2]]
		ball((a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2, 2.8)
	end
	c.x, c.y = (o.p.pelvis[1] + o.p.chest[1]) / 2, (o.p.pelvis[2] + o.p.chest[2]) / 2
	if o.done then o.cache = c end
	return c
end

local function support(self)
	local t = clock()
	if t - window > 1 / 60 then window, spent = t, 0 end
	if spent > BUDGET then return end                 -- over budget: last frame's floor stays
	local x, y = (self.p.pelvis[1] + self.p.chest[1]) / 2, (self.p.pelvis[2] + self.p.chest[2]) / 2
	local near, dist = {}, {}
	for o in pairs(bodies) do
		if o ~= self and not o.pins and (o.done or o.id < self.id) then
			local q = o.p.pelvis
			local d = (q[1] - x) ^ 2 + (q[2] - y) ^ 2
			if d < REACH * REACH then near[#near + 1], dist[o] = o, d end
		end
	end
	table.sort(near, function(a, b) return dist[a] < dist[b] end)
	local rests = {}
	for name, p in pairs(self.p) do
		local r, px, py, pz = RADIUS[name] or 1.3, p[1], p[2], p[3]
		local top = self.base[name]
		for i = 1, min(#near, NEAR) do
			local c = balls(near[i])
			for k = 1, #c, 4 do
				local dx, dy, rr = px - c[k], py - c[k + 1], r + c[k + 3]
				local d = dx * dx + dy * dy
				if d < rr * rr and pz > c[k + 2] - 4 then
					local h = c[k + 2] + sqrt(rr * rr - d)
					if h > top then top, rests[near[i]] = h, true end
				end
			end
		end
		self.floor[name] = max(self.base[name], min(top, pz + 2))
	end
	self.rests = rests
	spent = spent + clock() - t
end

-- what lay on this body falls again
local function disturb(self)
	self.cache = nil
	for o in pairs(bodies) do
		if o.rests and o.rests[self] then
			o.rests, o.cache = nil, nil
			if o.done then o.time, o.left, o.done = 0.5, 0, false end
		end
	end
end
function R.remove(self) bodies[self] = nil disturb(self) end

function R.update(self, dt)
	self.left = self.left + min(dt, 0.05)
	if not self.done then
		self.cache = nil
		if not self.pins and self.left >= STEP then support(self) end
	end
'''
sub('ragdoll.lua', 'function R.update(self, dt)\n\tself.left = self.left + min(dt, 0.05)\n', code)
sub('ragdoll.lua', 'done = false, p = {}, was = {}, floor = {}}', 'done = false, p = {}, was = {}, floor = {}, base = {}}\n\tserial = serial + 1\n\tself.id, bodies[self] = serial, true')
sub('ragdoll.lua', 'self.floor[name] = min(RADIUS[name] or 1.3, p[3])\n', 'self.floor[name] = min(RADIUS[name] or 1.3, p[3])\n\t\tself.base[name] = self.floor[name]\n')
# the registry has to be visible to R.new
sub('ragdoll.lua', 'function R.new(skel, pose, push, around, style)', 'local bodies, serial = setmetatable({}, {__mode = "k"}), 0\nfunction R.new(skel, pose, push, around, style)')
sub('ragdoll.lua', 'local bodies, serial = setmetatable({}, {__mode = "k"}), 0\nlocal clock', 'local clock')
sub('ragdoll.lua', 'if self.pins and not pins then', 'if pins and not self.pins then disturb(self) end\n\tif self.pins and not pins then')
sub('ragdoll.lua', 'function R.reframe(self, r, t)\n', 'function R.reframe(self, r, t)\n\tif self.rests ~= nil or self.done then disturb(self) end\n')
# disturb is used by pin and reframe, which come after its definition
sub('renderer.lua', 'if not body.drawn then drawBody(body) end\n', 'if not body.rag.done then body.drawn, body.moved = false, nil end      -- what it lay on went away\n\t\t\tif not body.drawn then drawBody(body) end\n')
sub('renderer.lua', 'if G.bodies[goon] then G.bodies[goon] = nil ', 'if G.bodies[goon] then Ragdoll.remove(G.bodies[goon].rag) G.bodies[goon] = nil ')
