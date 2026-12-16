-- Character shadows shaped by the posed 3D model.
--
-- The game's light and sun shadows are a height map: every shadow sprite is drawn into an "obstacle map" with one
-- height (a vertex attribute), then each floor pixel walks towards the light and is dark if something on the way
-- rises above the ray. The game's own characters are therefore flat cut-outs, all 185 high.
-- Here each character picture gets a second picture whose red channel is the model's height per pixel, the shadow
-- batch is given that picture, and the obstacle shaders are taught to read it (marked by a negative height, which no
-- sprite of the game has). Walls, light direction, distance and the sun all stay the game's.
--
-- The switch, at any time: UM3D.shadowMode = "model" (default), "flat" (a cut-out of the model's outline, like the
-- game's sprites) or "off" (the shadow batches as they were without this file). The patched shaders draw every sprite of
-- the game exactly as before, so they stay in place.
local U, log = ...
local lg = love.graphics
local M = {}

local TOP = 185                 -- the game's height of a standing character
local UNIT = TOP / 53           -- game height units per model pixel of height (the model stands about 53 high)

-- picture or sheet -> its height picture; kept across reloads, as the sprite batches are
U.shadowHeights = U.shadowHeights or setmetatable({}, {__mode = "k"})
local heights = U.shadowHeights
U.shadowBatches = U.shadowBatches or setmetatable({}, {__mode = "k"})       -- the batches given heights
local touched = U.shadowBatches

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
	bakeShader:send("scale", UNIT / ((shadowMapping and shadowMapping.maxHeight) or 500))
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

-- after a shadow sprite has been placed: image = the picture or sheet the batch was made with
function M.sprite(batch, slot, image, height)
	local mode = U.shadowMode
	if mode == "off" then
		if touched[batch] then
			batch:getSpritebatch():setTexture(image)
			batch:setVertexAttribute(slot, 1, 0, 0, 0, 0)
			batch:flushVertexData()
		end
		return
	end
	local h = heights[image]
	if not h then return end
	touched[batch] = true
	height = height or TOP
	local max = shadowMapping.maxHeight
	batch:setVertexAttributes(shadowMapping.vertexAttributes)       -- does nothing after the first time
	batch:getSpritebatch():setTexture(h)
	local own = mode == "flat" and height / max or -1
	-- x: height in the lights' obstacle maps, y and z: the small offset shadow (as the game's own sprites), w: unused
	batch:setVertexAttribute(slot, 1, own, math.max(1, math.min(2, height / 50)), height / max, 0)
	batch:flushVertexData()
end

---------------------------------------------------------------------------------------------- the obstacle shaders
-- the game's two, with one more case: a negative height = the height is in the picture's red channel
local VERTEX = [[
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
]]
local SINGLE = VERTEX .. [[
#ifdef PIXEL
	vec4 effect(vec4 color, Image texture, vec2 texCoords, vec2 screenCoords)
	{
		vec4 sampled = Texel(texture, texCoords);
]] .. VALUE .. [[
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
]] .. VALUE .. [[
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

if not M.install(shaders) then log("shadows: the game's obstacle shaders were not found, left as it was") return nil end
log("shadows: model-shaped")
return M
