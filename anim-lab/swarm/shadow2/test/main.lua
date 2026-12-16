-- see run.py. args: script dir of the game's shaders, the mod's files, the shadows folder
local lg = love.graphics
local logFile
local function say(...)
	local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end
	logFile:write(table.concat(t, " ") .. "\n") logFile:flush()
end
local function readAll(path) local f = assert(io.open(path, "rb"), "no file " .. path) local d = f:read("*a") f:close() return d end

---------------------------------------------------------------------------------------------- the game's own shaders
local function gameChunk(path, env)
	local chunk = assert(loadstring(readAll(path), path))
	setfenv(chunk, env)
	return chunk()
end
local function occlusionShaders(dir)
	local env = setmetatable({shaders = {}}, {__index = _G})
	gameChunk(dir .. "/shadowmap_occlusionmap_render.lua", env)
	return env.shaders
end
-- only the text of the ray walk is needed: every shader that file builds is left unbuilt
local function rayWalkCode(dir)
	local dummy = setmetatable({}, {__index = function() return function() end end})
	local env = setmetatable({shaders = {}, shadowMapping = {DOWNSAMPLE_DIVIDER = 4, SUN_DOWNSAMPLE_DIVIDER = 4, SUN_COARSE_CELLS = 4},
		love = {graphics = setmetatable({newShader = function() return dummy end}, {__index = function() return function() return {} end end})}},
		{__index = _G})
	pcall(gameChunk, dir .. "/shadowmap_shadow_render.lua", env)
	return assert(env.shaders.shadowmapRayWalkCode, "no ray walk code")
end

---------------------------------------------------------------------------------------------- the renderer, hooked
local function loadRenderer(files, shadowsDir, U)
	U.read = function(name)
		local f = io.open(name == "shadows.lua" and shadowsDir .. "/shadows.lua" or files .. "/" .. name, "rb")
		if not f then return nil end
		local d = f:read("*a") f:close() return d
	end
	local nothing = function() end
	local env = setmetatable({playerAvatar = {SECTIONS = {TORSO = 1}, draw = nothing, drawOutline = nothing, drawTorso = nothing,
		leaveVisibilityRange = nothing, clearAllSprites = nothing, remove = nothing}, shaders = U.gameShaders,
		shadowMapping = {maxHeight = 500, vertexAttributes = {{"heightFakeShadowOffsetHeightVisualized", "float", 4}}}, game = {}}, {__index = _G})
	local chunk = assert(loadstring(U.read("renderer.lua"), "renderer.lua"))
	setfenv(chunk, env)
	chunk(U, say)
	return env
end

-- the game's controlled batch as far as it matters: methods come from a class, screen drawing uses .spriteBatch
local Controlled = {}
Controlled.__index = Controlled
function Controlled:setVertexAttributes(format)
	if self.mesh then return end
	self.mesh = lg.newMesh(format, 16, "fan", "dynamic")
	self.spriteBatch:attachAttribute(format[1][1], self.mesh)
end
function Controlled:getSpritebatch() return self.spriteBatch end
function Controlled:setVertexAttribute(slot, _, a, b, c, d) for i = 1, 4 do self.mesh:setVertexAttribute((slot - 1) * 4 + i, 1, a, b, c, d) end end
function Controlled:flushVertexData() end
function Controlled:updateSpriteInstant(slot, ...) self.spriteBatch:set(slot, ...) end
function Controlled:deallocateSlot(slot) self.spriteBatch:set(slot, 0, 0, 0, 0, 0) end
Controlled.deallocateSlotInstant, Controlled.deallocateSlotFast = Controlled.deallocateSlot, Controlled.deallocateSlot
local function controlled(image)
	local self = setmetatable({spriteBatch = lg.newSpriteBatch(image, 4, "dynamic")}, Controlled)
	self.spriteBatch:add(0, 0, 0, 0, 0)
	return self
end
-- placed the way the renderer does it: update, then the shadows' hook; twice, as two frames
local function frames(hook, ctl, picture, height, ...)
	for _ = 1, 2 do ctl:updateSpriteInstant(1, ...) hook.sprite(ctl, 1, picture, height) end
end

---------------------------------------------------------------------------------------------- the checks
local function pixel(canvas, x, y) return (canvas:newImageData():getPixel(x, y)) end

local function checkShaders(original, patched)
	local tex = love.image.newImageData(4, 1)
	tex:setPixel(0, 0, 0, 0, 0, 0) tex:setPixel(1, 0, 0.25, 0, 0, 1) tex:setPixel(2, 0, 0.8, 0.5, 0.5, 0.4) tex:setPixel(3, 0, 0, 1, 1, 1)
	local image = lg.newImage(tex) image:setFilter("nearest", "nearest")
	local a, b = lg.newCanvas(4, 1), lg.newCanvas(4, 1)
	local function run(shader, value, multi)
		local sb = lg.newSpriteBatch(image, 1, "dynamic")
		sb:add(0, 0)
		if value then
			local mesh = lg.newMesh({{"heightFakeShadowOffsetHeightVisualized", "float", 4}}, 4, "fan", "dynamic")
			for i = 1, 4 do mesh:setVertexAttribute(i, 1, value, 0, 0, 0) end
			sb:attachAttribute("heightFakeShadowOffsetHeightVisualized", mesh)
		end
		lg.push("all") lg.origin()
		if multi then lg.setCanvas(a, b) else lg.setCanvas(a) end
		lg.clear(0, 0, 0, 1) lg.setBlendMode("lighten", "premultiplied") lg.setShader(shader) lg.draw(sb)
		lg.pop()
		local out = {}
		for x = 0, 3 do out[#out + 1] = math.floor(pixel(a, x, 0) * 255 + 0.5) end
		local out2 = {}
		if multi then for x = 0, 3 do out2[#out2 + 1] = math.floor(pixel(b, x, 0) * 255 + 0.5) end end
		return table.concat(out, ","), table.concat(out2, ",")
	end
	for _, value in ipairs({0.06, 0.37, 1}) do
		local o, n = run(original.occlusionHeightRender, value), run(patched.occlusionHeightRender, value)
		assert(o == n, "single differs for a game sprite: " .. o .. " / " .. n)
		local om, om2 = run(original.occlusionHeightMultiRender, value, true)
		local nm, nm2 = run(patched.occlusionHeightMultiRender, value, true)
		assert(om == nm and om2 == nm2, "multi differs for a game sprite")
		say("ok: game sprite height", value, "gives the same texels as the game's shader:", o)
	end
	local n = run(patched.occlusionHeightRender, -1)
	assert(n == "0,64,204,0", "model heights: " .. n)
	local m1, m2 = run(patched.occlusionHeightMultiRender, -1, true)
	assert(m1 == n and m2 == n)
	say("ok: model marker reads red where solid:", n)
	say("sprite with NO height attribute (the mod's shadow batches now), original shader, this GPU:", run(original.occlusionHeightRender, nil),
		"(255 = wall high)")
end

---------------------------------------------------------------------------------------------- the pictures
local MAP, LIGHT_H = 256, 300 / 500
local function main(args)
	local gameDir, files, shadowsDir = args[1], args[2], args[3]
	logFile = assert(io.open(shadowsDir .. "/test_log.txt", "w"))
	say("GPU:", select(4, lg.getRendererInfo()))
	local original = occlusionShaders(gameDir)
	local U = {gameShaders = {occlusionHeightRender = original.occlusionHeightRender, occlusionHeightMultiRender = original.occlusionHeightMultiRender}}
	loadRenderer(files, shadowsDir, U)
	assert(U.shadows, "shadows.lua did not load")
	say("ok: the current renderer.lua loads with the new shadows.lua")
	local patched = U.gameShaders
	checkShaders(original, patched)

	local ray = lg.newShader("#pragma language glsl3\nfloat obstacleHeight(Image h, vec2 uv) { return Texel(h, uv).r; }\n" .. rayWalkCode(gameDir) .. [[
uniform Image cells; uniform vec2 mapSize, emitter; uniform float lightHeight;
vec4 effect(vec4 color, Image obstacles, vec2 uv, vec2 sc) {
	vec2 at = love_PixelCoord.xy / mapSize;
	float start = Texel(obstacles, at).r;
	float d = length(emitter - at) * 2.0;
	if (d >= 1.0 || start >= lightHeight || isRayBlocked(obstacles, cells, mapSize, at, emitter, start, lightHeight)) return vec4(0.0, 0.0, 0.0, 1.0);
	float v = mix(max(0.4, 0.8 + 0.2 * start / lightHeight), 0.0, d);          // the game's falloff
	return vec4(v, v, v, 1.0);
}
]])
	local downsample = lg.newShader("#pragma language glsl3\n" .. [[
vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
	ivec2 p = ivec2(love_PixelCoord.xy) * 4; float hi = 0.0; float lo = 1.0;
	for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) { float h = texelFetch(tex, p + ivec2(i, j), 0).r; hi = max(hi, h); lo = min(lo, h); }
	return vec4(hi, lo, 0.0, 1.0);
}]])
	-- the exact shadow of the model on the floor, for comparison only: every vertex thrown from the light onto the ground
	local project = lg.newShader("#pragma language glsl3\n" .. [[
#ifdef VERTEX
attribute vec4 BoneIndex; attribute vec4 BoneWeight;
uniform mat4 bones[64];
uniform vec2 centre, light, turn; uniform float lightZ, unit;
vec4 position(mat4 transform_projection, vec4 v) {
	mat4 skin = bones[int(BoneIndex.x)] * BoneWeight.x + bones[int(BoneIndex.y)] * BoneWeight.y
	          + bones[int(BoneIndex.z)] * BoneWeight.z + bones[int(BoneIndex.w)] * BoneWeight.w;
	vec3 p = (skin * vec4(v.xyz, 1.0)).xyz;
	vec2 q = vec2(-p.x, p.y);                  // picture coordinates, y down
	vec2 at = centre + vec2(turn.x * q.x - turn.y * q.y, turn.y * q.x + turn.x * q.y);
	at = light + (at - light) * (lightZ / (lightZ - clamp(p.z * unit, 0.0, lightZ * 0.9)));
	return transform_projection * vec4(at, 0.0, 1.0);
}
#endif
#ifdef PIXEL
vec4 effect(vec4 color, Image t, vec2 uv, vec2 sc) { return vec4(1.0); }
#endif
]])

	local K, acts, rigs, identity = U.K, U.acts, U.rigs, U.identity
	local NB = #identity
	local function pad(m, n) for b = n + 1, NB do m[b] = identity[b] end return m end
	local function posed(rig, name, p)
		local pose = acts.pose({S = rig.S, base = rig.base, name = name, p = p or 0.25, t = 0.3, phase = p or 0.25, speed = name:find("walk") and 40 or 0, turn = 0})
		return pad(K.matrices(rig.S, pose), rig.S.n)
	end
	local goonMeta = loadstring(U.read("data/goon.lua"))()
	local Ragdoll = loadstring(U.read("ragdoll.lua"))()
	local function fallen(rig)
		local rag = Ragdoll.new(goonMeta, pad(K.matrices(rig.S, K.fromMatrices(rig.S, rig.base.idle[1])), rig.S.n), {0.8, 0.6}, nil, "dead")
		while not rag.done do Ragdoll.update(rag, 0.05) end
		local m = Ragdoll.matrices(rag)
		local cx, cy = Ragdoll.middle(rag)
		for b = 1, #m do m[b][4], m[b][8] = m[b][4] - math.floor(cx + 0.5), m[b][8] - math.floor(cy + 0.5) end
		return pad(m, #m)
	end

	-- scenes: the character, where the light is from it (pixels), how it is turned, a wall
	local scenes = {
		{"goon standing, light left", rigs.goon, posed(rigs.goon, "bandit1_idle", 0.2), 96, -48, 6, 0},
		{"player aiming mp5, light below", rigs.player, posed(rigs.player, "player_mp5_aim", 0.2), 96, 8, 46, 0.5},
		{"player walking, light up-left", rigs.player, posed(rigs.player, "player_unarmed_walk", 0.3), 96, -34, -30, 2.2},
		{"ragdoll, light right", rigs.goon, fallen(rigs.goon), 120, 50, 4, 0},
		{"goon, light far right, wall", rigs.goon, posed(rigs.goon, "bandit1_idle", 0.6), 96, 66, 0, 0, wall = true},
	}

	local function canvas(w, fmt) local c = lg.newCanvas(w, w, {format = fmt or "rgba8", dpiscale = 1, msaa = 0}) c:setFilter("nearest", "nearest") return c end
	local obstacles, cells, lit, mask = canvas(MAP, "r8"), canvas(MAP / 4, "rg8"), canvas(MAP), canvas(MAP)
	local emitter = {MAP / 2, MAP / 2}
	local VIEW, ZOOM = 150, 3
	local W, H = VIEW * ZOOM * 3, #scenes * VIEW * ZOOM + 24
	local sheet = lg.newCanvas(W, H)
	lg.setCanvas(sheet) lg.clear(0.08, 0.08, 0.1, 1)
	lg.setColor(1, 1, 0.6)
	for i, title in ipairs({"now: model outline, one height", "shaped, self-shading (previous)", "NEW: shaped, no self-shading"}) do
		lg.print(title, (i - 1) * VIEW * ZOOM + 8, 6)
	end
	lg.setCanvas()

	for row, s in ipairs(scenes) do
		local name, rig, m, size, lx, ly, rot = unpack(s)
		local picture = canvas(size)
		U.draw3d(m, picture, rig.model, size)
		-- the character is put so that the light (map centre) is (lx, ly) away from it
		local cx, cy = emitter[1] - lx, emitter[2] - ly
		local wall = s.wall and {cx - 26, cy - 40, 5, 44}
		-- heights in the model, for the log
		local data = U.shadowHeights[picture]:newImageData()
		local top = 0
		for y = 0, size - 1 do for x = 0, size - 1 do local r, _, _, a = data:getPixel(x, y) if a > 0 then top = math.max(top, r * 500) end end end
		say(name, ": highest texel", math.floor(top), "game units (game's standing sprite = 185, its bodies = 30)")
		local stats = {}
		for col = 1, 3 do
			U.shadowMode = col == 1 and "flat" or "model"
			U.shadowSelf = col == 2
			local ctl = controlled(picture)
			frames(U.shadows, ctl, picture, row == 4 and 30 or 185, cx, cy, rot, 1, 1, size / 2, size / 2)
			lg.push("all")
			lg.setCanvas(obstacles) lg.clear(0, 0, 0, 1)
			lg.setBlendMode("lighten", "premultiplied")
			lg.setShader(patched.occlusionHeightRender)
			lg.draw(ctl:getSpritebatch())
			lg.setShader()
			if wall then lg.setColor(1, 0, 0) lg.rectangle("fill", unpack(wall)) lg.setColor(1, 1, 1) end
			lg.setBlendMode("replace", "premultiplied")
			lg.setCanvas(cells) lg.setShader(downsample) lg.draw(obstacles, 0, 0, 0, 0.25, 0.25)
			lg.setCanvas(lit) lg.setShader(ray)
			ray:send("cells", cells) ray:send("mapSize", {MAP, MAP}) ray:send("emitter", {emitter[1] / MAP, emitter[2] / MAP}) ray:send("lightHeight", LIGHT_H)
			lg.draw(obstacles)
			if false then
				lg.setCanvas(mask) lg.clear(0, 0, 0, 0) lg.setShader(project)
				project:send("bones", "row", unpack(m))
				project:send("centre", {cx, cy}) project:send("light", emitter) project:send("turn", {math.cos(rot), math.sin(rot)})
				project:send("lightZ", 300) project:send("unit", 185 / 53)
				lg.draw(rig.model.mesh)
				lg.setCanvas(lit) lg.setShader() lg.setBlendMode("alpha") lg.setColor(0, 0, 0, 1) lg.draw(mask) lg.setColor(1, 1, 1)
			end
			do
				lg.setCanvas() lg.setShader()
				local heightsData, litData = obstacles:newImageData(), lit:newImageData()
				local own, dark, floor = 0, 0, {}
				local pic = picture:newImageData()
				local c, sn = math.cos(-rot), math.sin(-rot)
				for y = 0, MAP - 1 do for x = 0, MAP - 1 do
					local dx, dy = x + 0.5 - cx, y + 0.5 - cy
					local u, v = math.floor(c * dx - sn * dy + size / 2), math.floor(sn * dx + c * dy + size / 2)
					local mine = u >= 0 and v >= 0 and u < size and v < size and select(4, pic:getPixel(u, v)) > 0.5
					local black = litData:getPixel(x, y) == 0
					if mine then own = own + 1 if black then dark = dark + 1 end
					elseif black then floor[y * MAP + x] = true end
				end end
				stats[col] = {own = own, dark = dark, floor = floor}
				if col == 3 then
					local differ, total = 0, 0
					for k in pairs(stats[2].floor) do total = total + 1 if not floor[k] then differ = differ + 1 end end
					for k in pairs(floor) do if not stats[2].floor[k] then differ = differ + 1 end end
					say(string.format("%s: own pixels black %d -> %d of %d (flat: %d); floor shadow %d pixels, %d differ", name,
						stats[2].dark, dark, own, stats[1].dark, total, differ))
				end
			end
			-- floor, then the character, both times the light
			local view = canvas(MAP)
			lg.setCanvas(view) lg.setShader() lg.setBlendMode("alpha")
			lg.clear(0.62, 0.56, 0.47, 1)
			lg.setColor(0.55, 0.49, 0.41) for i = 0, MAP, 16 do lg.rectangle("fill", i, 0, 1, MAP) lg.rectangle("fill", 0, i, MAP, 1) end
			if wall then lg.setColor(0.3, 0.32, 0.36) lg.rectangle("fill", unpack(wall)) end
			lg.setColor(1, 1, 1)
			lg.draw(picture, cx, cy, rot, 1, 1, size / 2, size / 2)
			local final = canvas(MAP)
			local tint = lg.newShader([[uniform Image lit; vec4 effect(vec4 c, Image t, vec2 uv, vec2 sc) {
				vec3 v = Texel(t, uv).rgb; float l = Texel(lit, uv).r; return vec4(v * (0.36 + 0.9 * l), 1.0); }]])
			lg.setCanvas(final) lg.setShader(tint) tint:send("lit", lit) lg.draw(view)
			lg.setShader() lg.setColor(1, 0.9, 0.3) lg.circle("fill", emitter[1], emitter[2], 2.5)
			lg.setCanvas(sheet) lg.setColor(1, 1, 1)
			local function inside(v) return math.max(0, math.min(MAP - VIEW, v)) end
			local vx, vy = math.floor(cx + lx * 0.15 - VIEW / 2 - (lx > 20 and 34 or lx < -20 and -34 or 0)), math.floor(cy - VIEW / 2 - (ly > 20 and 34 or ly < -20 and -34 or 0))
			vx, vy = inside(vx), inside(vy)
			lg.draw(final, lg.newQuad(vx, vy, VIEW, VIEW, MAP, MAP), (col - 1) * VIEW * ZOOM, 24 + (row - 1) * VIEW * ZOOM, 0, ZOOM, ZOOM)
			if col == 1 then lg.print(name, 6, 24 + (row - 1) * VIEW * ZOOM + 4) end
			lg.pop()
		end
	end
	local file = assert(io.open(shadowsDir .. "/preview.png", "wb"))
	file:write(sheet:newImageData():encode("png"):getString()) file:close()
	say("ok: preview.png")

	-- cost: the extra passes per redrawn character, and the model itself beside it
	local picture, sheetPic = canvas(96), canvas(96 * 8)
	local m = scenes[1][3]
	local function clock(n, f)
		picture:newImageData()
		local t = love.timer.getTime()
		for i = 1, n do f(i) end
		if U.shadowHeights[picture] then U.shadowHeights[picture]:newImageData() end picture:newImageData()
		return (love.timer.getTime() - t) / n * 1000
	end
	local hook = U.shadows
	local a, b = {}, {}
	for round = 1, 7 do
		U.shadows = nil
		a[round] = clock(500, function() U.draw3d(m, picture, rigs.goon.model, 96) end)
		U.shadows = hook
		b[round] = clock(500, function(i) U.draw3d(m, picture, rigs.goon.model, 96) hook.sheet(sheetPic, 96, 8, i % 64 + 1, picture) end)
	end
	table.sort(a) table.sort(b)
	local without, with = a[4], b[4]
	say(string.format("per character redraw: %.3f ms without shadows, %.3f ms with them (CPU+GPU, this machine, game running beside it)", without, with))
	-- nothing extra on screen: what the game draws from the batch (.spriteBatch, no shader, or its offset-shadow
	-- shader) is the same picture with and without the module; only getSpritebatch() gives the heights
	local function screen(ctl)
		local c = canvas(128)
		lg.push("all") lg.origin() lg.setCanvas(c) lg.clear(0.3, 0.3, 0.3, 1) lg.setShader() lg.setColor(1, 1, 1, 1) lg.draw(ctl.spriteBatch) lg.pop()
		return c:newImageData():getString()
	end
	local function obstacle(ctl)
		local c = canvas(128, "r8")
		lg.push("all") lg.origin() lg.setCanvas(c) lg.clear(0, 0, 0, 1) lg.setBlendMode("lighten", "premultiplied")
		lg.setShader(patched.occlusionHeightRender) lg.draw(ctl:getSpritebatch()) lg.pop()
		local data, levels, n, top = c:newImageData(), {}, 0, 0
		for y = 0, 127 do for x = 0, 127 do local v = math.floor(data:getPixel(x, y) * 255 + 0.5)
			if v > 0 and not levels[v] then levels[v] = true n = n + 1 end top = math.max(top, v) end end
		return n, top
	end
	local plain = controlled(picture) plain:updateSpriteInstant(1, 16, 16)
	local ctl = controlled(picture)
	for _, mode in ipairs({"model", "flat", "off", "model"}) do
		U.shadowMode = mode
		frames(hook, ctl, picture, 185, 16, 16)
		assert(screen(ctl) == screen(plain), mode .. ": the screen differs")
		assert(ctl.spriteBatch:getTexture() == picture, mode .. ": the drawn batch's texture changed")
		local n, top = obstacle(ctl)
		say("ok:", mode, "- screen identical to the plain batch; obstacle map:", n, "different heights, highest", top, "/ 255")
		assert(mode ~= "model" or n > 3) assert(mode ~= "flat" or n == 1) assert(mode ~= "off" or n == 0)
	end
	do
		U.shadowMode, U.shadowSelf = "model", false
		local function map(w, ox, oy)
			local c = canvas(w, "r8")
			lg.push("all") lg.origin() lg.setCanvas(c) lg.clear(0, 0, 0, 1) lg.setBlendMode("lighten", "premultiplied")
			lg.setShader(patched.occlusionHeightRender)
			if ox > 0 then lg.setScissor(ox, oy, 128, 128) end
			lg.translate(ox, oy) lg.draw(ctl:getSpritebatch()) lg.pop()
			return c:newImageData()
		end
		local alone, slot, n = map(128, 0, 0), map(512, 256, 128), 0
		for y = 0, 127 do for x = 0, 127 do if math.abs(alone:getPixel(x, y) - slot:getPixel(x + 256, y + 128)) > 1.5 / 255 then n = n + 1 end end end
		assert(n == 0, "atlas slot differs in " .. n .. " pixels")
		say("ok: an atlas slot gives the same map as a map of its own")
	end
	ctl:deallocateSlot(1)
	assert(obstacle(ctl) == 0, "a freed slot still throws a shadow")
	say("ok: a freed slot leaves the obstacle map")
	local t = love.timer.getTime()
	for _ = 1, 10000 do frames(hook, ctl, picture, 185, 16, 16) end
	say(string.format("per sprite update: %.4f ms CPU", (love.timer.getTime() - t) / 20000 * 1000))
	say("done")
end

function love.load(args)
	local ok, err = xpcall(function() main(args) end, debug.traceback)
	if not ok then if logFile then say("FAILED:", err) end print(err) end
	love.event.quit(ok and 0 or 1)
end
function love.errorhandler(msg) print(msg, debug.traceback()) return function() return 1 end end
