-- Character shadows shaped by the posed 3D model.
--
-- The game's light and sun shadows are a height map: every shadow sprite is drawn into an "obstacle map" with one
-- height (a vertex attribute), then each floor pixel walks towards the light and is dark if something on the way
-- rises above the ray. A picture with one height throws a cone. Here each character picture gets a second picture
-- with the model's height per pixel, and the obstacle shaders are taught to read it (marked by a negative height,
-- which no sprite of the game has).
--
-- The height picture must NEVER be a game batch's texture: the game draws shadow batches on screen too (it showed as
-- a red wash). So it sits in a love SpriteBatch of its own, which only getSpritebatch() hands out - and only the
-- obstacle passes ask for that (player line of sight, light maps, sun). Screen drawing and the small offset shadow
-- use the batch's .spriteBatch field and stay as they were.
--
-- The switch, at any time: UM3D.shadowMode = "model" (default), "flat" (one height, the outline) or "off".
-- UM3D.shadowTall (default 1) scales the heights: lower = shorter shadows.
-- No self-shading: one height per texel serves both as blocker and as the height a pixel is lit from, so a character's
-- low parts would fall in the shadow of its own high ones. In the obstacle pass each of its texels is therefore raised
-- to the highest the same picture reaches between it and the light, so rays it starts clear the character itself. The
-- shadow around it keeps its features, drawn out a little away from the light. That needs the light's position, which
-- is the middle of the obstacle map (of the scissor slot in the atlas). Not done for the sun (no position).
-- UM3D.shadowSelf = true brings the self-shading back.
local U, log = ...
local lg = love.graphics
local M = {}

local TOP = 185                 -- the game's height of a standing character
local UNIT = TOP / 53           -- game height units per model pixel of height (the model stands about 53 high)
local SLOTS = 256               -- sprites per batch that can throw a shaped shadow

-- picture or sheet -> its height picture; kept across reloads, as the sprite batches are
U.shadowHeights = U.shadowHeights or setmetatable({}, {__mode = "k"})
local heights = U.shadowHeights

local function heightsFor(picture)
	local h = heights[picture]
	if not h then
		h = lg.newCanvas(picture:getWidth(), picture:getHeight(), {format = "rgba8", dpiscale = 1, msaa = 0})
		h:setFilter("nearest", "nearest")
		lg.push("all") lg.origin() lg.setScissor() lg.setCanvas(h) lg.clear(0, 0, 0, 0) lg.pop()
		heights[picture] = h
	end
	return h
end

local bakeShader = lg.newShader([[
#pragma language glsl3
uniform Image info;          // one texel per picture pixel: b = height in model pixels, a = how much is covered
uniform float scale;         // model pixels of height -> obstacle map value
vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
	ivec2 p = ivec2(love_PixelCoord.xy);
	if (texelFetch(tex, p, 0).a < 0.5) return vec4(0.0);
	vec4 a = texelFetch(info, p, 0);
	float h = a.a > 0.0 ? a.b : 0.0;
	if (a.a <= 0.0) {                            // the outline drawn around the model: as high as what it borders
		ivec2 last = textureSize(info, 0) - 1;
		ivec2 dirs[4] = ivec2[4](ivec2(1, 0), ivec2(0, 1), ivec2(-1, 0), ivec2(0, -1));
		for (int k = 0; k < 4; k++) {
			vec4 b = texelFetch(info, clamp(p + dirs[k], ivec2(0), last), 0);
			if (b.a > 0.0) h = max(h, b.b);
		}
	}
	return vec4(clamp(max(h, 1.0) * scale, 0.0, 1.0), 0.0, 0.0, 1.0);
}
]])

-- after a model has been drawn: final = its finished picture, info = the one-value-per-pixel buffer, target = where it goes
function M.bake(target, final, info)
	if U.shadowMode == "off" then return end
	local out = heightsFor(target)
	lg.push("all")
	lg.origin() lg.setScissor() lg.setColor(255, 255, 255, 255) lg.setColorMask(true, true, true, true) lg.setDepthMode()
	lg.setCanvas(out) lg.clear(0, 0, 0, 0)
	lg.setBlendMode("replace", "premultiplied")
	lg.setShader(bakeShader)
	bakeShader:send("info", info)
	bakeShader:send("scale", UNIT * (U.shadowTall or 1) / ((shadowMapping and shadowMapping.maxHeight) or 500))
	lg.draw(final)
	lg.pop()
end

-- a picture copied into a cell of a sheet: its heights go along
function M.sheet(sheet, size, cols, cell, picture)
	local from = heights[picture]
	if not from then return end
	local out = heightsFor(sheet)
	local col, row = (cell - 1) % cols, math.floor((cell - 1) / cols)
	lg.push("all")
	lg.origin() lg.setShader() lg.setColor(255, 255, 255, 255) lg.setColorMask(true, true, true, true)
	lg.setCanvas(out) lg.setScissor(col * size, row * size, size, size) lg.clear(0, 0, 0, 0)
	lg.setBlendMode("replace", "premultiplied") lg.draw(from, col * size, row * size)
	lg.pop()
end

---------------------------------------------------------------------------------------------- the shadow sprites
local ATTRIBUTE = "heightFakeShadowOffsetHeightVisualized"
local heightAttribute        -- every vertex: x = -1, "the height is in the picture"
local function newProxy(picture)
	if not heightAttribute then
		heightAttribute = lg.newMesh({{ATTRIBUTE, "float", 4}}, SLOTS * 4, "fan", "static")
		local v = {} for i = 1, SLOTS * 4 do v[i] = {-1, 0, 0, 0} end
		heightAttribute:setVertices(v)
	end
	local sb = lg.newSpriteBatch(picture, SLOTS, "dynamic")
	sb:attachAttribute(ATTRIBUTE, heightAttribute)
	return {sb = sb, count = 0}
end
local function place(p, slot, ...)
	if slot > SLOTS then return end
	while p.count < slot do p.sb:add(0, 0, 0, 0, 0) p.count = p.count + 1 end
	p.sb:set(slot, ...)
end

-- called by an obstacle pass just before it draws: tell the shader where this map's light is
local function aim()
	local shader = lg.getShader()
	if not (shader and shader:hasUniform("lightAt")) then return end
	local canvas = lg.getCanvas()
	local env = shadowMapping.getEnvCaster and shadowMapping:getEnvCaster()
	local x, y, w, h = lg.getScissor()
	if not x and canvas then x, y, w, h = 0, 0, canvas:getWidth(), canvas:getHeight() end
	local on = x and not U.shadowSelf and not (env and env.realBuffer == canvas)
	shader:send("lightAt", on and {x + w / 2, y + h / 2, 1} or {0, 0, 0})
end

-- this one batch object (never the class): mirror its sprites, and hand the mirror to the obstacle passes
local function follow(batch, picture)
	local o = batch.um3dShadow
	if not o then
		o = {update = batch.updateSpriteInstant, get = batch.getSpritebatch, free = batch.deallocateSlot,
			freeNow = batch.deallocateSlotInstant, freeFast = batch.deallocateSlotFast}
		batch.um3dShadow = o
	end
	if o.owner == M then return o end
	o.owner, o.proxy = M, newProxy(picture)
	batch.updateSpriteInstant = function(self, slot, ...)
		o.update(self, slot, ...)
		place(o.proxy, slot, ...)
	end
	batch.getSpritebatch = function(self)
		local mode = U.shadowMode
		if mode == "off" or mode == "flat" then return o.get(self) end
		aim()
		return o.proxy.sb
	end
	for name, was in pairs({deallocateSlot = o.free, deallocateSlotInstant = o.freeNow, deallocateSlotFast = o.freeFast}) do
		batch[name] = function(self, slot, ...)
			if slot <= o.proxy.count then o.proxy.sb:set(slot, 0, 0, 0, 0, 0) end
			return was(self, slot, ...)
		end
	end
	return o
end

-- after a shadow sprite has been placed: image = the picture or sheet the batch was made with
function M.sprite(batch, slot, image, height)
	local h = heights[image]
	local o = batch.um3dShadow
	if not o and (U.shadowMode == "off" or not h) then return end
	o = follow(batch, h or image)
	height = height or TOP
	local max = shadowMapping.maxHeight
	batch:setVertexAttributes(shadowMapping.vertexAttributes)       -- does nothing after the first time
	o.get(batch):setTexture(image)                                  -- the batch the game draws keeps the picture
	if h then o.proxy.sb:setTexture(h) end
	local mode = U.shadowMode
	-- x: the batch's own height in the obstacle maps (none while the proxy stands in for it), y and z: the small
	-- offset shadow (as the game's own sprites), w: unused
	batch:setVertexAttribute(slot, 1, mode == "flat" and height / max or 0,
		math.max(1, math.min(2, height / 50)), mode == "off" and 0 or height / max, 0)
	batch:flushVertexData()
end

---------------------------------------------------------------------------------------------- the obstacle shaders
-- the game's two, with one more case: a negative height = the height is in the picture's red channel
local VERTEX = [[
uniform vec3 lightAt;          // the light in obstacle map pixels, z: 1 when known
varying float vHeight;
#ifdef VERTEX
	attribute vec4 heightFakeShadowOffsetHeightVisualized;
	vec4 position(mat4 transform_projection, vec4 vertex_position)
	{
		vHeight = heightFakeShadowOffsetHeightVisualized.x;
		return transform_projection * vertex_position;
	}
#endif
]]
local VALUE = [[
		float solid = ceil(sampled.a);
		float height = vHeight < 0.0 ? sampled.r * solid : min(vHeight, solid);
		if (vHeight < 0.0 && lightAt.z > 0.5 && solid > 0.0) {
			vec2 to = lightAt.xy - love_PixelCoord;
			float away = length(to);
			vec2 dir = to / max(away, 0.001);
			// picture coordinates per obstacle map pixel towards the light, whatever the sprite's turn and the map's scale
			vec2 stride = dFdx(texCoords) / dFdx(love_PixelCoord.x) * dir.x + dFdy(texCoords) / dFdy(love_PixelCoord.y) * dir.y;
			// Each texel takes the highest of the picture between it and the light (three lines a texel apart, half
			// steps, so the neighbours' own values are covered). Exact would be lower by the ray's rise; that left a
			// third of the self-shading behind, rounding being as large as the rise per texel.
			vec2 side = dFdx(texCoords) / dFdx(love_PixelCoord.x) * -dir.y + dFdy(texCoords) / dFdy(love_PixelCoord.y) * dir.x;
			for (int i = 1; i <= 80 && float(i) * 0.5 < away - 1.0; i++) {
				vec2 along = texCoords + stride * (float(i) * 0.5);
				float there = max(Texel(PICTURE, along).r, max(Texel(PICTURE, along + side).r, Texel(PICTURE, along - side).r));
				height = max(height, there);
			}
		}
]]
local SINGLE = VERTEX .. [[
#ifdef PIXEL
	vec4 effect(vec4 color, Image texture, vec2 texCoords, vec2 screenCoords)
	{
		vec4 sampled = Texel(texture, texCoords);
]] .. VALUE:gsub("PICTURE", "texture") .. [[
		return vec4(height, 0.0, 0.0, 1.0);
	}
#endif
]]
local MULTI = VERTEX .. [[
#ifdef PIXEL
	uniform Image MainTex;
	void effect()
	{
		vec4 sampled = Texel(MainTex, VaryingTexCoord.xy);
		vec2 texCoords = VaryingTexCoord.xy;
]] .. VALUE:gsub("PICTURE", "MainTex") .. [[
		love_Canvases[0] = vec4(height, 0.0, 0.0, 1.0);
		love_Canvases[1] = vec4(height, 0.0, 0.0, 1.0);
	}
#endif
]]

function M.install(set)
	if not (set and set.occlusionHeightRender and set.occlusionHeightMultiRender) then return false end
	set.um3dOrig = set.um3dOrig or {set.occlusionHeightRender, set.occlusionHeightMultiRender}
	local single, multi = lg.newShader(SINGLE), lg.newShader(MULTI)
	set.occlusionHeightRender, set.occlusionHeightMultiRender = single, multi
	return true
end

if not (shadowMapping and shadowMapping.vertexAttributes) then log("shadows: the game's shadow mapping was not found") return nil end
if not M.install(shaders) then log("shadows: the game's obstacle shaders were not found") return nil end
log("shadows: model-shaped")
return M
