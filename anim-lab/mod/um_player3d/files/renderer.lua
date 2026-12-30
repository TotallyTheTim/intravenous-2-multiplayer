-- Draws the player from the 3D model. The model is pixelated facing "up", then that image is rotated like the game's
-- own sprites. Passes: 1 skinned mesh at 4x with depth -> 2 one value per game pixel -> 3 shading -> 4 border -> 5,6 tidy.
local U, log = ...
local ffi = require("ffi")
local said, saidCount = U.said or {}, 0
U.said = said
local function say(reason)
	reason = tostring(reason)
	if said[reason] or saidCount >= 60 then return end
	said[reason], saidCount = true, saidCount + 1
	log(reason)
end
-- something beside the picture: its failure must not cost the picture
local function try(what, f, ...)
	local ok, err = pcall(f, ...)
	if not ok then say(what .. ": " .. tostring(err)) end
	return ok, err
end
local lg, lfs = love.graphics, love.filesystem
local function fileData(name) return lfs.newFileData(assert(U.read("data/" .. name), "missing data/" .. name), name) end
local S, SS = 64, 4
local meta = loadstring(U.read("data/meta.lua"))()
local anchor = loadstring(U.read("data/anchor.lua"))()
local goonMeta = loadstring(U.read("data/goon.lua"))()
-- the goon's skeleton may have bones of its own (the two sides of an open shirt): the shader takes the larger count
-- the player's own look, per surface (data/steve.lua with steve.bin and steve_matid.png); without it the plain model
local steve = U.read("data/steve.lua")
steve = steve and loadstring(steve)()
-- the goons' and civilians' own looks (data/outfits, one per variant of the game's sprites), on the player's skeleton
local outfits = U.read("data/outfits/outfits.lua")
outfits = outfits and loadstring(outfits)()
-- the two bones after the skeletons': what is held in the hand (a gun) and a second thing (magazine, knife, phone)
local NB, NM = math.max(meta.bones, #goonMeta.names) + 2, math.max(#meta.names, #goonMeta.names > 0 and #goonMeta.ramps or 0, steve and #steve.names or 0)
NM = math.max(NM, outfits and #outfits.names or 0)
local GUNBONE, PROPBONE = NB - 1, NB

local HEAD = "#pragma language glsl3\n"
local geometry = lg.newShader(HEAD .. [[
varying vec3 vNormal; varying vec2 vUV; varying float vZ; varying float vPart;
#ifdef VERTEX
attribute vec3 VertexNormal; attribute vec4 BoneIndex; attribute vec4 BoneWeight; attribute float PartId;
uniform mat4 bones[]] .. NB .. [[];
uniform float middle; uniform float gearHide[12];
vec4 position(mat4 transform_projection, vec4 v) {
	mat4 skin = bones[int(BoneIndex.x)] * BoneWeight.x + bones[int(BoneIndex.y)] * BoneWeight.y
	          + bones[int(BoneIndex.z)] * BoneWeight.z + bones[int(BoneIndex.w)] * BoneWeight.w;
	vec3 p = (skin * vec4(v.xyz, 1.0)).xyz;
	vec3 n = mat3(skin) * VertexNormal;
	p.xy = -p.xy; n.xy = -n.xy;                       // the model faces -y; sprites face up
	float gear = floor((VertexTexCoord.x + 0.5) * 0.5);      // outfits: u + 2 * the gear this corner is part of
	vNormal = n; vUV = VertexTexCoord.xy - vec2(2.0 * gear, 0.0); vZ = p.z; vPart = PartId;
	vec4 clip = transform_projection * vec4((p.x + middle) * 4.0, (middle - p.y) * 4.0, 0.0, 1.0);
	clip.z = (-p.z / 128.0) * clip.w;                 // higher up is nearer the camera
	if (gearHide[int(gear)] > 0.5) clip = vec4(2.0, 2.0, 2.0, 1.0);        // gear that let go is drawn on its own (cloth.lua)
	return clip;
}
#endif
#ifdef PIXEL
uniform Image matId;
void effect() {
	float m = floor(Texel(matId, vec2(vUV.x, 1.0 - vUV.y)).r * 255.0 + 0.5);
	love_Canvases[0] = vec4(m, vPart, vZ, 1.0);
	love_Canvases[1] = vec4(normalize(vNormal), Texel(matId, vec2(vUV.x, 1.0 - vUV.y)).g - 0.5);      // muscle relief
}
#endif
]])

local shrink = lg.newShader(HEAD .. [[
uniform Image s0; uniform Image s1;
void effect() {
	ivec2 p = ivec2(love_PixelCoord.xy) * 4;
	int mats[16]; int parts[16]; vec3 n = vec3(0.0); float h = 0.0; float cav = 0.0; int count = 0;
	for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) {
		vec4 a = texelFetch(s0, p + ivec2(i, j), 0);
		if (a.a < 0.5) continue;
		mats[count] = int(a.r + 0.5); parts[count] = int(a.g + 0.5); h += a.b;
		vec4 b = texelFetch(s1, p + ivec2(i, j), 0); n += b.xyz; cav += b.a; count++;
	}
	if (count == 0) { love_Canvases[0] = vec4(0.0, -1.0, -1000.0, 0.0); love_Canvases[1] = vec4(0.0, 0.0, 1.0, 1.0); return; }
	int mat = 0; int part = 0; int bm = 0; int bp = 0;
	for (int a = 0; a < count; a++) {
		int cm = 0; int cp = 0;
		for (int b = 0; b < count; b++) { if (mats[b] == mats[a]) cm++; if (parts[b] == parts[a]) cp++; }
		if (cm > bm || (cm == bm && mats[a] < mat)) { bm = cm; mat = mats[a]; }
		if (cp > bp || (cp == bp && parts[a] < part)) { bp = cp; part = parts[a]; }
	}
	love_Canvases[0] = vec4(float(mat), float(part), h / float(count), float(count) / 16.0);
	love_Canvases[1] = vec4(normalize(n), cav / float(count));
}
]])

local held = loadstring(U.read("data/held/held.lua"))()
local HELD = NM                          -- first material of the guns and other held things
NM = NM + #held.names
local COMMON = HEAD .. "#define HELD " .. HELD .. "\n#define NM " .. NM .. "\n#define SKIN " .. meta.skin .. "\n#define VEST " .. meta.vest .. "\n#define SHIRT " .. meta.shirt .. "\n"
local shading = lg.newShader(COMMON .. [[
uniform Image d0; uniform Image d1;
uniform vec3 ramps[NM * 5]; uniform float bias[NM]; uniform vec4 cuts[NM]; uniform vec3 lightDir;
uniform float power, ao, lift, midHeight, line, dropBy, cover, skinCover, flatSkin, cavity, underOn, rim;
vec4 at(ivec2 p) { ivec2 last = textureSize(d0, 0) - 1;
	if (p.x < 0 || p.y < 0 || p.x > last.x || p.y > last.y) return vec4(0.0, -1.0, -1000.0, 0.0); return texelFetch(d0, p, 0); }
bool isOn(vec4 a) { return a.a >= (int(a.r + 0.5) == SKIN ? skinCover : cover) - 0.001; }
bool isSkin(ivec2 p) { vec4 a = at(p); return isOn(a) && int(a.r + 0.5) == SKIN; }
void effect() {
	ivec2 p = ivec2(love_PixelCoord.xy);
	vec4 a = at(p);
	int m = int(a.r + 0.5);
	if (!isOn(a)) { love_Canvases[0] = vec4(0.0); love_Canvases[1] = vec4(float(m), 0.0, a.a, 1.0); return; }
	float h = a.b;
	float lam = clamp(dot(texelFetch(d1, p, 0).xyz, normalize(lightDir)), 0.0, 1.0);
	float near = -1000.0;
	for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) near = max(near, at(p + ivec2(x, y)).b);
	float occ = clamp((near - h - 1.5) / 9.0, 0.0, 1.0);
	float light = pow(lam, power) - ao * occ + lift * clamp((h - midHeight) / 8.0, -1.0, 1.0) + bias[m] + cavity * texelFetch(d1, p, 0).a
	            - rim * (1.0 - clamp(texelFetch(d1, p, 0).z, 0.0, 1.0));      // outfits: sides of limbs turn darker
	int level = int(light >= cuts[m].x) + int(light >= cuts[m].y) + int(light >= cuts[m].z) + int(light >= cuts[m].w);
	ivec2 dirs[4] = ivec2[4](ivec2(1, 0), ivec2(0, 1), ivec2(-1, 0), ivec2(0, -1));
	bool crease = false; bool underVest = false;
	for (int k = 0; k < 4; k++) {
		vec4 b = at(p + dirs[k]);
		if (b.g >= 0.0 && int(b.g + 0.5) != int(a.g + 0.5) && b.b > h + line) crease = true;
		if (underOn > 0.5 && m == SHIRT && int(b.r + 0.5) == VEST && b.a > 0.0 && b.b > h - 0.2) underVest = true;
	}
	if (m == SKIN && flatSkin > 0.5) level = (!isSkin(p + ivec2(1, 0)) || !isSkin(p + ivec2(0, 1))) ? 2 : (lam > 0.75 ? 4 : 3);
	if (crease) level = max(level - int(dropBy), 0);
	if (underVest) level = max(level - 2, 0);
	love_Canvases[0] = vec4(ramps[m * 5 + level], 1.0);
	love_Canvases[1] = vec4(float(m), 1.0, a.a, 1.0);
}
]])

local border = lg.newShader(COMMON .. [[
uniform Image info; uniform vec3 outline; uniform float rimHalf;
vec4 at(ivec2 p) { ivec2 last = textureSize(info, 0) - 1;
	if (p.x < 0 || p.y < 0 || p.x > last.x || p.y > last.y) return vec4(0.0); return texelFetch(info, p, 0); }
bool sunk(ivec2 p) {                                   // a partly covered edge pixel becomes the border itself
	vec4 a = at(p);
	if (a.g < 0.5 || int(a.r + 0.5) == SKIN || int(a.r + 0.5) >= HELD || a.b >= rimHalf) return false;
	return at(p + ivec2(1, 0)).g < 0.5 || at(p + ivec2(-1, 0)).g < 0.5 || at(p + ivec2(0, 1)).g < 0.5 || at(p + ivec2(0, -1)).g < 0.5;
}
vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
	ivec2 p = ivec2(love_PixelCoord.xy);
	if (at(p).g > 0.5) return sunk(p) ? vec4(outline, 1.0) : texelFetch(tex, p, 0);
	ivec2 dirs[4] = ivec2[4](ivec2(1, 0), ivec2(0, 1), ivec2(-1, 0), ivec2(0, -1));
	for (int k = 0; k < 4; k++) {
		vec4 b = at(p + dirs[k]);
		if (b.g > 0.5 && int(b.r + 0.5) != SKIN && int(b.r + 0.5) < HELD && !sunk(p + dirs[k])) return vec4(outline, 1.0);
	}
	return vec4(0.0);
}
]])

local tidy = lg.newShader(HEAD .. [[
uniform vec3 outline;
vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
	ivec2 p = ivec2(love_PixelCoord.xy);
	vec4 c = texelFetch(tex, p, 0);
	if (c.a < 0.5 || dot(abs(c.rgb - outline), vec3(255.0)) >= 8.0) return c;
	ivec2 dirs[4] = ivec2[4](ivec2(1, 0), ivec2(0, 1), ivec2(-1, 0), ivec2(0, -1));
	int solid = 0;
	for (int k = 0; k < 4; k++) {
		ivec2 q = p + dirs[k];
		if (q.x >= 0 && q.y >= 0 && q.x < textureSize(tex, 0).x && q.y < textureSize(tex, 0).y && texelFetch(tex, q, 0).a > 0.5) solid++;
	}
	return solid <= 1 ? vec4(0.0) : c;
}
]])

local function canvas(w, format)
	local c = lg.newCanvas(w, w, {format = format or "rgba8", dpiscale = 1, msaa = 0})
	c:setFilter("nearest", "nearest")
	return c
end
local function buffers(size)
	return {size = size, big0 = canvas(size * SS, "rgba16f"), big1 = canvas(size * SS, "rgba16f"),
		depth = lg.newCanvas(size * SS, size * SS, {format = "depth24", dpiscale = 1}),
		small0 = canvas(size, "rgba16f"), small1 = canvas(size, "rgba16f"), col = canvas(size), info = canvas(size, "rgba16f"), work = canvas(size)}
end
local sizes = {[S] = buffers(S)}

-- the meshes: each with its material map and colours
local outline = {meta.outline[1] / 255, meta.outline[2] / 255, meta.outline[3] / 255}
local function perMaterial(cuts) local t = {} for m = 1, NM do t[m] = cuts end return t end
local HELDCUTS = {0.2, 0.45, 0.68, 0.93}
local function fill(list, value) local t = {} for m = 1, NM do t[m] = m > HELD and value or (list and list[m]) or (type(value) == "table" and {0.21, 0.41, 0.6, 0.99} or 0) end return t end

-- look: the model's own shade thresholds (per material; `down` for bodies on the floor), outline and fold darkening
local function loadModel(meshFile, matFile, ramps, bias, look, indexFile)
	local bin = fileData(meshFile)
	local count = bin:getSize() / (17 * 4)
	local mesh = lg.newMesh({{"VertexPosition", "float", 3}, {"VertexNormal", "float", 3}, {"VertexTexCoord", "float", 2},
		{"BoneIndex", "float", 4}, {"BoneWeight", "float", 4}, {"PartId", "float", 1}}, count, "triangles", "static")
	mesh:setVertices(bin)
	if indexFile then mesh:setVertexMap(fileData(indexFile), "uint32") end
	local image = lg.newImage(fileData(matFile), {linear = true})
	image:setFilter("nearest", "nearest")
	local flat = {}
	for m = 1, NM do
		local ramp = m > HELD and held.ramps[m - HELD] or ramps[m] or ramps[1]
		for l = 1, 5 do local c = ramp[l] flat[#flat + 1] = {c[1] / 255, c[2] / 255, c[3] / 255} end
	end
	local o = look and look.outline
	return {mesh = mesh, matImage = image, ramps = flat, bias = fill(bias, 0.1), format = mesh:getVertexFormat(),
		cuts = fill(look and look.cuts or perMaterial(meta.cuts), HELDCUTS), cutsDown = fill(look and look.cutsDown or perMaterial(meta.cuts), HELDCUTS),
		outline = o and {o[1] / 255, o[2] / 255, o[3] / 255} or outline, drop = look and look.drop or meta.drop, cavity = look and look.cavity or 0, rim = look and look.rim or 0, flatSkin = look and 0 or 1,
		under = indexFile and 0 or 1, file = meshFile, index = indexFile}
end
local operator = steve and loadModel("steve.bin", "steve_matid.png", steve.ramps, steve.bias, steve)
	or loadModel("model.bin", "matid.png", meta.ramps, meta.bias)
local goonModel = loadModel("goon.bin", "goon_matid.png", goonMeta.ramps, goonMeta.bias, goonMeta)
-- the guns and the small things, each a mesh on its own bone, coloured by a strip of material numbers
local heldImage
do
	local data = love.image.newImageData(#held.names, 1)
	for i = 0, #held.names - 1 do data:setPixel(i, 0, (HELD + i) / 255, 0.5, 0, 1) end
	heldImage = lg.newImage(data, {linear = true})
	heldImage:setFilter("nearest", "nearest")
end
local function loadHeld(name, bone)
	local bin = fileData("held/" .. name .. ".bin")
	local count = bin:getSize() / (17 * 4)
	local data = love.data.newByteData(bin:getSize())
	ffi.copy(data:getFFIPointer(), bin:getFFIPointer(), bin:getSize())
	local f = ffi.cast("float*", data:getFFIPointer())
	for i = 0, count - 1 do f[i * 17 + 8] = bone - 1 end
	local mesh = lg.newMesh(operator.format, count, "triangles", "static")
	mesh:setVertices(data)
	return mesh
end
local guns, props = {}, {}
for _, name in ipairs(held.guns) do guns[name] = loadHeld(name, GUNBONE) end
for _, name in ipairs(held.props) do props[name] = loadHeld("p_" .. name, PROPBONE) end

-- poses: a list of bone matrices per frame
-- all frames are copied into Lua tables at load: a pointer into the file data dangles once that is collected
local function loadClip(name, frames, count)
	local data = fileData(name)
	local floats = ffi.cast("const float*", data:getPointer())
	local clip = {}
	for frame = 0, frames - 1 do
		clip[frame + 1] = {}
		for b = 0, NB - 1 do
			local m = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}       -- bones this model does not have
			if b < count then for i = 0, 15 do m[i + 1] = floats[(frame * count + b) * 16 + i] end end
			clip[frame + 1][b + 1] = m
		end
	end
	data:release()
	return clip
end
local function motion(prefix, count)
	local function load(kind)
		local name = "base_" .. prefix .. "_" .. kind .. ".bin"
		return loadClip(name, fileData(name):getSize() / (count * 64), count)
	end
	local m = {idle = load("idle"), walk = load("walk"), run = load("run")}
	-- the pack's one-handed vault, either hand (without the files the climb keeps the standing pose)
	for _, kind in ipairs({"vault", "vault_m"}) do
		local ok, clip = pcall(load, kind)
		if ok then m[kind] = clip end
	end
	return m
end
local identity = {}
for b = 1, NB do identity[b] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1} end

local function send(shader, name, ...) if shader:hasUniform(name) then shader:send(name, ...) end end

-- shade thresholds part of the way from standing (0) to lying (1). A cut of 9 means "never": brought to just past the
-- brightest light first, so a shade does not arrive all at once at the end of the fade
local function cutsAt(model, down)
	if down == true or down == 1 then return model.cutsDown end
	if not down or down == 0 then return model.cuts end
	local out = {}
	for m, a in ipairs(model.cuts) do
		local b, t = model.cutsDown[m], {}
		for i = 1, 4 do
			local from, to = math.min(a[i], 1.3), math.min(b[i], 1.3)
			t[i] = from + (to - from) * down
		end
		out[m] = t
	end
	return out
end

-- extra: {held = {meshes}, occluder = {bones, model} drawn into the depth only, down = bodies' shade thresholds (0..1)}
local function draw3d(bones, target, model, size, midHeight, extra)
	model, size = model or operator, size or S
	sizes[size] = sizes[size] or buffers(size)
	local B = sizes[size]
	local big0, big1, depth, small0, small1, col, info, work = B.big0, B.big1, B.depth, B.small0, B.small1, B.col, B.info, B.work
	lg.push("all")
	lg.origin() lg.setScissor() lg.setColor(255, 255, 255, 255) lg.setColorMask(true, true, true, true)
	lg.setMeshCullMode("none")

	lg.setCanvas({big0, big1, depthstencil = depth})
	lg.clear({0, 0, 0, 0}, {0, 0, 0, 0}, false, 1)
	lg.setBlendMode("replace", "premultiplied")
	lg.setDepthMode("lequal", true)
	lg.setShader(geometry)
	geometry:send("bones", "row", unpack(bones))
	send(geometry, "middle", size / 2)
	send(geometry, "matId", model.matImage)
	if extra and extra.occluder then
		lg.setColorMask(false, false, false, false)
		geometry:send("bones", "row", unpack(extra.occluder[1]))
		lg.draw(extra.occluder[2].mesh)
		lg.setColorMask(true, true, true, true)
		geometry:send("bones", "row", unpack(bones))
	end
	if extra and extra.wound then extra.wound.geometry(geometry, model) else lg.draw(model.mesh) end
	if extra and extra.held and extra.held[1] then
		send(geometry, "matId", heldImage)
		for _, mesh in ipairs(extra.held) do lg.draw(mesh) end
	end
	lg.setDepthMode()

	lg.setCanvas(small0, small1)
	lg.setShader(shrink)
	send(shrink, "s0", big0) send(shrink, "s1", big1)
	lg.rectangle("fill", 0, 0, size, size)

	lg.setCanvas(col, info)
	lg.setShader(shading)
	send(shading, "d0", small0) send(shading, "d1", small1)
	shading:send("ramps", unpack(model.ramps))
	send(shading, "bias", unpack(model.bias))
	shading:send("cuts", unpack(cutsAt(model, extra and extra.down))) send(shading, "lightDir", meta.light)
	send(shading, "flatSkin", model.flatSkin) send(shading, "cavity", model.cavity) send(shading, "rim", model.rim) send(shading, "underOn", model.under)
	send(shading, "power", meta.power) send(shading, "ao", meta.ao) send(shading, "lift", meta.lift) send(shading, "midHeight", midHeight or meta.midHeight)
	send(shading, "line", meta.line) send(shading, "dropBy", model.drop) send(shading, "cover", meta.cover) send(shading, "skinCover", meta.skinCover)
	lg.rectangle("fill", 0, 0, size, size)
	if extra and extra.wound then extra.wound.paint(B, size, bones) end

	lg.setCanvas(work) lg.clear(0, 0, 0, 0)
	lg.setShader(border)
	send(border, "info", info) send(border, "outline", model.outline) send(border, "rimHalf", meta.rimHalf)
	lg.draw(col)

	lg.setShader(tidy)
	send(tidy, "outline", model.outline)
	lg.setCanvas(col) lg.clear(0, 0, 0, 0) lg.draw(work)
	lg.setCanvas(target) lg.clear(0, 0, 0, 0) lg.draw(col)
	if U.shadows then U.shadows.bake(target, col, small0) end
	lg.pop()
end

---------------------------------------------------------------------------------------------- posing
local function chunk(name, ...)
	return assert(loadstring(assert(U.read(name), "missing " .. name), "um3d/" .. name))(...)
end
local K = chunk("pose.lua")
local acts = chunk("acts.lua", K)
local Ragdoll = chunk("ragdoll.lua")
local Knock = chunk("knock.lua")
do local src = U.read("shadows.lua") U.shadows = src and setfenv(assert(loadstring(src, "um3d/shadows.lua")), getfenv(1))(U, log) or nil end
local gait = chunk("gait.lua", K)
local mover = chunk("motion.lua", K, acts, gait)
U.gait, U.motion = gait, mover
local skelP = loadstring(U.read("data/skel_p.lua"))()
local rigs = {
	player = {S = K.skeleton(skelP.names, skelP.heads), base = motion("p", #skelP.names), model = operator},
	goon = {S = K.skeleton(goonMeta.names, goonMeta.heads), base = motion("g", #goonMeta.names), model = goonModel},
}
U.K, U.acts, U.rigs, U.identity, U.meta, U.draw3d = K, acts, rigs, identity, meta, draw3d
rigs.goon.meta = goonMeta

-- the outfits' skeleton for a falling body: the player's joints, the bone ends as long as the goon's
local outfitMeta
if outfits then
	local at = {}
	for i, n in ipairs(goonMeta.names) do at[n] = i end
	outfitMeta = {names = skelP.names, heads = skelP.heads, tails = {}}
	for i, n in ipairs(skelP.names) do
		local h, g = skelP.heads[i], at[n]
		local a, b = goonMeta.heads[g], goonMeta.tails[g]
		outfitMeta.tails[i] = {h[1] + b[1] - a[1], h[2] + b[2] - a[2], h[3] + b[3] - a[3]}
	end
end
-- who is drawn as what: the variant of the game's sprites (goon.animVar) picks the outfit. Loaded when first seen.
-- A variant without an outfit keeps its sprites; without any outfits at all the goons get the one goon model
local dressed = {}
U.dressed = dressed
-- the classes whose sprites are the variants; story characters have the field too but draw sprites of their own
local VARIED = {goon = true, pedestrian = true, decor = true, follower = true, cutscene_actor_base = true}
local function rigFor(owner)
	if not owner or not VARIED[owner.class] then return nil end
	if not outfits then return owner.class == "goon" and rigs.goon or nil end
	local name = owner.animVar
	local look = name and outfits.looks[name]
	if not look then
		say("sprites kept, no model for " .. tostring(owner.class) .. " " .. tostring(name))
		return nil
	end
	local rig = dressed[name]
	if not rig then
		local ok, model = try("outfit " .. name .. " not loaded", loadModel, "outfits/" .. name .. ".bin", "outfits/matid.png", look.ramps, {}, look,
			"outfits/" .. name .. ".idx")
		rig = ok and {S = rigs.player.S, base = rigs.player.base, model = model, meta = outfitMeta} or rigs.goon
		dressed[name] = rig
		if wounds then try("wounds of " .. name, wounds.ready, rig) end
	end
	return rig
end
U.rigFor = rigFor
local function gameChunk(name, ...) return setfenv(assert(loadstring(assert(U.read(name), "missing " .. name), "um3d/" .. name)), getfenv(1))(...) end
local wounds
-- dropped guns as the 3D guns (dropped.lua)
local dropped
do local ok, d = pcall(gameChunk, "dropped.lua", U, log, draw3d, guns, NB)
if ok then dropped = d else log("no 3D guns on the floor: " .. tostring(d)) end end
do local ok, w = pcall(function() local w = gameChunk("wounds.lua", U, log, gameChunk("wound_core.lua"), Ragdoll, gameChunk) w.install() return w end)
if ok then wounds = w else log("no wounds: " .. tostring(w)) end end
-- blood on the floor and in the air (gore.lua)
local gore
if wounds then
	local ok, g = pcall(function() return gameChunk("gore.lua", wounds, gameChunk("blood.lua"), gameChunk("bits.lua"), gameChunk("gel.lua")) end)
	if ok then gore = g else log("no blood of our own: " .. tostring(g)) end
end
-- gear that can be shot loose (cloth.lua)
local cloth
U.geometry = geometry
do local ok, c = pcall(gameChunk, "cloth.lua", U, log, NB)
if ok then cloth = c else log("no loose gear: " .. tostring(c)) end end

local PS, GS = 96, 96                                  -- picture sizes: room for a long gun and a body lying down
local UP = (PS - S) / 2                                 -- the head anchors were measured in a 64 picture

-- skin matrices for the shader from a pose: all bones the shader has, the held things in their own two
local function matricesOf(rig, pose)
	local m, at = K.matrices(rig.S, pose)
	for b = rig.S.n + 1, NB do m[b] = identity[b] end
	local list = {}
	for _, key in ipairs({"gun", "prop"}) do
		local h = pose[key]
		local mesh = h and (key == "gun" and guns[h.name] or key == "prop" and props[h.name])
		if mesh then
			local r, p = h.r, h.p
			m[key == "gun" and GUNBONE or PROPBONE] = {r[1], r[2], r[3], p[1], r[4], r[5], r[6], p[2], r[7], r[8], r[9], p[3], 0, 0, 0, 1}
			list[#list + 1] = mesh
		end
	end
	return m, list, at
end

---------------------------------------------------------------------------------------------- the game's things
local D = U.drive or setmetatable({}, {__mode = "k"})       -- actor -> what it is doing
U.drive = D
local G = U.goons or {}
U.goons = G

-- a point of the world (and a height) in the coordinates of a sprite's model
local function toModel(e, wx, wy, z)
	local c, s = math.cos(e.rot), math.sin(e.rot)
	local dx, dy = wx - e.x, wy - e.y
	local qx, qy = c * dx + s * dy + e.px - e.size / 2, -s * dx + c * dy + e.py - e.size / 2
	return {-qx, qy, z or 0}
end
-- the turn and shift that take a sprite's model coordinates to the world-aligned ones bodies are kept in:
-- x = -(world x), y = world y
local function toWorld(x, y, rot, px, py, size)
	local c, s = math.cos(rot), math.sin(rot)
	local kx, ky = size / 2 - px, size / 2 - py
	return {c, s, 0, -s, c, 0, 0, 0, 1}, {-x - c * kx + s * ky, y + s * kx + c * ky, 0}
end

local DOORS = {door = true, keycard_door = true, door_garage = true, hideout_door = true, door_sliding = true, door_elevator = true, door_inoperable = true}
local USABLE = {interaction_handle = true, light_switch = true, breaker_box = true, vending_machine = true, closet = true, security_monitor = true,
	generator = true, smoke_valve = true, car = true, sitable_object = true, security_camera = true, interact_point = true, interactable_object = true}
local ITEMS = {dropped_weapon = true, ammo_pickup = true, money_pickup = true, armor = true, keycard = true, bandage = true, throwing_knife = true,
	mod_blueprint = true, objective_pickup = true, dropped_magazine = true}
for k in pairs(DOORS) do USABLE[k] = true end

local function spotOf(obj)
	if DOORS[obj.class] and obj.jointX then                 -- the handle: near the edge away from the hinge
		return obj.jointX + (obj.x - obj.jointX) * 1.6, obj.jointY + (obj.y - obj.jointY) * 1.6, 27
	end
	if obj.getCenter then
		local ok, x, y = pcall(obj.getCenter, obj)
		if ok and x then return x, y, ITEMS[obj.class] and 3 or 29 end
	end
	return obj.x, obj.y, ITEMS[obj.class] and 3 or 29
end
-- the nearest thing of these classes in front of the actor
local function nearest(owner, list)
	local objects = game.worldObject and game.worldObject.getObjects and game.worldObject:getObjects()
	if not objects then return nil end
	local x, y = owner:getPos()
	local a = math.rad(owner:getAngleRotation())
	local fx, fy = math.cos(a), math.sin(a)
	local best, bx, by, bz
	for _, obj in ipairs(objects) do
		if list[obj.class] and obj.x and (obj.x - x) ^ 2 + (obj.y - y) ^ 2 < 120 * 120 then
			local ox, oy, oz = spotOf(obj)
			local dx, dy = ox - x, oy - y
			local d = math.sqrt(dx * dx + dy * dy)
			local ahead = d > 0.1 and (dx * fx + dy * fy) / d or 1
			local score = d * (1.6 - ahead * 0.6)
			if d < 52 and (not best or score < best) then best, bx, by, bz = score, ox, oy, oz end
		end
	end
	return bx, by, bz
end
-- the goon a takedown is about, or the body: nearest of the kind that `want` accepts
local function nearGoon(owner, want, reach)
	local x, y = owner:getPos()
	local best, found
	for avatar in pairs(G.slots or {}) do
		local goon = avatar.owner
		if goon and goon ~= owner and want(goon) then
			local gx, gy = goon:getPos()
			local body = G.bodies and G.bodies[goon]
			if body then gx, gy = -body.cx, body.cy end
			local d = (gx - x) ^ 2 + (gy - y) ^ 2
			if d < reach * reach and (not best or d < best) then best, found = d, avatar end
		end
	end
	return found
end

local TAKEDOWN = {choke_goon = true, kill_goon = true, finish_off = true, grab_body = true}
local REACHING = {interact = USABLE, lockpick_enter = USABLE, lockpick_loop = USABLE, lockpick_finish = USABLE, knock = USABLE, knock_repeat = USABLE,
	plant_bomb = USABLE, take_item = ITEMS, crawl_take_item = ITEMS, crawl_interact = USABLE, kick_door = DOORS, kick_torso = DOORS, kick_legs = DOORS}

-- the thing this action is aimed at, as a function giving a point of the world
local function findTarget(owner, st, action)
	if TAKEDOWN[action] then
		local other
		if action == "choke_goon" or action == "kill_goon" then
			local t = owner.state and owner.state.target
			other = t and t.getAvatar and t:getAvatar() or nearGoon(owner, function(g) return not g.dead end, 48)
		else
			other = nearGoon(owner, function(g) return g.dead or g.unconscious end, 60)
		end
		if not other then return nil end
		return function()
			local o = other.owner
			local body = G.bodies and G.bodies[o]
			if body then
				local p = body.rag.p.chest
				return -p[1], p[2], math.max(4, p[3])
			end
			local d = D[o]
			if d and d.neck then return d.neck[1], d.neck[2], d.neck[3] end
			local gx, gy = o:getPos()
			return gx, gy, 39
		end
	end
	local list = REACHING[action]
	if not list then return nil end
	local x, y, z = nearest(owner, list)
	-- the item is gone once taken: use what was in reach just before
	if not x and list == ITEMS and st.item and love.timer.getTime() - st.item[4] < 1 then x, y, z = st.item[1], st.item[2], st.item[3] end
	if not x then return nil end
	return function() return x, y, z end
end

---------------------------------------------------------------------------------------------- one actor, one frame
-- the wall being climbed, seen from where the picture is: how far ahead its middle is, and its height
local function ledgeOf(owner, o, rot, name)
	if not name:find("climb_over") then return nil end
	local s = owner.state
	if not (s and s.startX and s.endX) then return nil end
	local dx, dy = s.endX - s.startX, s.endY - s.startY
	local l = math.sqrt(dx * dx + dy * dy)
	if l < 1 then return nil end
	-- the player's climb starts 12 px before the near face and ends 18 past the far one (player_controller
	-- evalClimbableWall), so the length gives the thickness and the middle is not quite halfway
	local thick, mid = acts.LEDGE.t, l / 2
	if owner == game.playerActor then thick = math.max(2, math.min(30, l - 30)) mid = 12 + thick / 2 end
	local h = name:find("high") and acts.LEDGE.high or acts.LEDGE.low
	local w = s.climbWallData
	if w and w.getClimbHeight then
		local ok, v = pcall(w.getClimbHeight, w)
		if ok and type(v) == "number" and v > 0 then h = math.max(8, math.min(acts.LEDGE.high, v * acts.LEDGE.low / 85)) end
	end
	return {d = (s.startX - o[1]) * dx / l + (s.startY - o[2]) * dy / l + mid, h = h, t = thick}
end

-- place = {x, y, rot, px, py, size} of the picture; returns the pose, the animation's name and the actor's record
local function drive(owner, avatar, rig, place, force)
	local torso = avatar.curAnimObjs[playerAvatar.SECTIONS.TORSO][1]
	local anim = avatar.curSectionAnim[playerAvatar.SECTIONS.TORSO]
	local name = force and force.name or anim and tdas.getAnimName(anim)
	if not name then
		name = D[owner] and D[owner].key or owner == game.playerActor and "player_unarmed_idle" or "actor_unarmed_idle"
		say("no animation name, drawn as " .. name)
	end
	local st = D[owner]
	if not st then st = {t = love.timer.getTime()} D[owner] = st end
	local now = love.timer.getTime()
	local dt = math.min(now - st.t, 0.1)
	st.t = now
	local action = acts.parse(name).action
	if st.seen ~= name then
		st.seen = name
		local _, found = try("target of " .. name, findTarget, owner, st, action)
		st.target = type(found) == "function" and found or nil
	end
	-- remember what is within reach to pick up, for the moment it is gone
	if owner == game.playerActor and (not st.look or now - st.look > 0.25) and not REACHING[action] then
		st.look = now
		local ix, iy, iz = nearest(owner, ITEMS)
		if ix then st.item = {ix, iy, iz, now} end
	end
	local p = force and force.p or (torso and torso:getCycle()) or 0
	local target
	if force and force.target then target = force.target
	elseif st.target then
		local ok, wx, wy, wz = pcall(st.target)
		if ok and wx then target = toModel(place, wx, wy, wz) else st.target = nil end
	end
	local c, sn = math.cos(place.rot), math.sin(place.rot)
	local kx, ky = place.size / 2 - place.px, place.size / 2 - place.py
	local o = {place.x + c * kx - sn * ky, place.y + sn * kx + c * ky}
	local ok, ledge = try("the wall", ledgeOf, owner, o, place.rot, name)
	local args = {S = rig.S, base = rig.base, name = name, p = p, t = now, dt = dt, origin = o, rot = place.rot, target = target,
		ledge = ok and ledge or nil, speed = force and force.speed}
	if force and force.p then args.origin = nil end          -- previews have no ground
	local done, pose = try("pose of " .. name, mover.frame, st, args)
	if not done then
		args.name, args.target, args.ledge, args.origin = "actor_unarmed_idle", nil, nil, nil
		st.from = nil
		pose = mover.frame(st, args)
	end
	return pose, name, st
end

---------------------------------------------------------------------------------------------- on the player
local screen = lg.newCanvas(PS, PS, {format = "rgba8", dpiscale = 1, msaa = 0})
screen:setFilter("nearest", "nearest")
local quad = lg.newQuad(0, 0, PS, PS, PS, PS)
local batch, slot, ox, oy
if U.batch and U.size == PS then batch, slot, screen = U.batch, U.slot, U.screen      -- kept across reloads
else U.avatar = nil end
U.size = PS

-- the game places its own sprite for an animation as usual; this shrinks it (and its shadow) to nothing
local function hide(anim)
	if anim.spriteBatch and anim.spriteID and anim.curFrame then
		anim.spriteBatch:updateSprite(anim.spriteID, anim.curFrame, anim.x or 0, anim.y or 0, 0, 0, 0, 0, 0)
		if anim.shadowSpriteBatch and anim.shadowSpriteID then
			anim.shadowSpriteBatch:updateSpriteInstant(anim.shadowSpriteID, anim.curFrame, 0, 0, 0, 0, 0)
		end
	end
end

local function animsOf(av)
	local list = {}
	for _, anim in ipairs(av.curActiveAnims or {}) do list[#list + 1] = anim end
	for _, section in pairs(playerAvatar.SECTIONS) do
		for _, anim in ipairs(av.curAnimObjs and av.curAnimObjs[section] or {}) do list[#list + 1] = anim end
	end
	for _, id in ipairs(av.curAnims or {}) do list[#list + 1] = av.animations[id] end
	return list
end
local function placed(a) return a and a.x and a.spriteBatch and a.shadowSpriteBatch and a.images end
local function pictureAnim(av)
	local torso = av.curAnimObjs[playerAvatar.SECTIONS.TORSO]
	torso = torso and torso[1]
	if placed(torso) then return torso end
	for _, a in ipairs(animsOf(av)) do
		if placed(a) then return a end
	end
end

local shadow, shadowSlot = U.shadow, U.shadowSlot
local made = 0
-- one batch for the model and one for its shadow, made like the game's own; again after a new level (new avatar)
local function ensureBatches(torso, avatar)
	if batch and shadow and U.avatar == avatar then return end
	if batch and slot then pcall(batch.deallocateSlot, batch, slot) end
	if shadow and shadowSlot then pcall(shadow.deallocateSlot, shadow, shadowSlot) end
	local base, baseShadow = torso.spriteBatch, torso.shadowSpriteBatch
	batch = render:initActorSpritebatch("um_player3d", screen, 4, "dynamic", nil, base.resetPostDraw, base.fillWhenNecessary, base.alwaysActive, true)
	batch:setDrawCallback(base:getDrawCallback())
	batch:setShader(base:getShader())
	batch:setWorldSortHeight(base:getWorldSortHeight())
	batch:setWorldDepthWrite(base:getWorldDepthWrite())
	slot = batch:allocateSlot()
	batch:increaseVisibility()
	local isNew
	shadow, isNew = spriteBatchController:newSpriteBatch("um_player3d_shadows", screen, 4, "dynamic", baseShadow.depth, false, true, false, true)
	if isNew then shadow:setShouldSortSprites(false) end
	shadow:setDrawCallback(baseShadow:getDrawCallback())
	shadowSlot = shadow:allocateSlot()
	shadow:increaseVisibility()
	avatar:addShadowSpritebatch(shadow)
	if not torso.noFakeShadows then fakeShadows:addFakeShadowSpriteBatch(shadow, game.fogOfWar) end
	U.batch, U.slot, U.screen, U.shadow, U.shadowSlot, U.avatar = batch, slot, screen, shadow, shadowSlot, avatar
	log("sprite batches made")
end

U.enabled = true
U.lastError = nil
local G_carrying
local function drawModel(self, ply, plain)
	local torso = pictureAnim(self)
	if not torso then
		say("player: nothing placed to draw by")
		return false
	end
	ensureBatches(torso, self)
	local anim = self.curSectionAnim[playerAvatar.SECTIONS.TORSO]
	if anim == ply.ANIM_UNARMED_IDLE then ox, oy = torso.origOffX, torso.origOffY end
	local gox, goy = ox or anchor.gameW / 2, oy or anchor.gameH / 2
	local x, y = torso.x, torso.y
	local rot = torso.rot + torso.images.rotOffset
	-- the head goes where the game's standing head is
	local px, py = anchor.ourHeadX + UP + (gox - anchor.gameHeadX), anchor.ourHeadY + UP + (goy - anchor.gameHeadY)
	local place = {x = x, y = y, rot = rot, px = px, py = py, size = PS}
	local force = plain or U.force
	if not force and G.carrying then
		local name = anim and tdas.getAnimName(anim) or ""
		if not name:find("grab") then force = {name = "player_carry_body"} end
	end
	local rig = rigs.player
	local pose, name = drive(ply, self, rig, place, force)
	if not pose then return false end
	local m, held = matricesOf(rig, pose)
	draw3d(m, screen, rig.model, PS, nil, {held = held})
	U.playerPose, U.playerMatrices, U.place = pose, m, place
	batch:setColor(255, 255, 255, 255 * (torso.alpha or 1))
	batch:updateSprite(slot, quad, x, y, rot, 1, 1, px, py)
	shadow:updateSpriteInstant(shadowSlot, quad, x, y, rot, 1, 1, px, py)
	if U.shadows then U.shadows.sprite(shadow, shadowSlot, screen) end
	shadow:markAsActive()
	if batch.worldPass then batch:setSpriteHeight(slot, ply:getRenderHeight()) end
	batch:markAsActive()
	U.state = {px = px, py = py, anim = anim, name = name, x = x, y = y, rot = rot}
	return true
end

U.origDraw = U.origDraw or playerAvatar.draw
playerAvatar.draw = function(self, x, y)
	local ply = game and game.playerActor
	if not U.enabled or not ply or ply:getAvatar() ~= self then return U.origDraw(self, x, y) end
	-- the game places its own sprites (and their shadow) as usual; then they are shrunk to nothing
	U.origDraw(self, x, y)
	local depth = lg.getStackDepth()
	local ok, drawn = pcall(drawModel, self, ply)
	if not ok then
		while lg.getStackDepth() > depth do lg.pop() end       -- restores canvas, shader, blend and depth modes
		U.lastError = drawn
		say("player draw: " .. tostring(drawn))
		ok, drawn = pcall(drawModel, self, ply, {name = "player_unarmed_idle"})
		if not ok then
			while lg.getStackDepth() > depth do lg.pop() end
			say("player sprites shown: " .. tostring(drawn))
			if batch and slot and U.avatar == self then pcall(batch.updateSprite, batch, slot, quad, 0, 0, 0, 0, 0) end
		end
	end
	U.showing = ok and drawn
	if U.showing then
		for _, a in ipairs(animsOf(self)) do try("hiding the player's sprites", hide, a) end
	end
end

-- The game paints the body sprite itself, outside the sprite batches, for the see-through "ghost" in the dark and
-- behind walls (drawOutline) and for plain body drawing (drawTorso). Paint our picture there instead; the caller has
-- already set colour, shader and blending.
local function drawOurs(self, x, y)
	local s = U.state
	if not (U.enabled and U.showing and s and U.avatar == self) then return false end
	local torso = self.curAnimObjs[playerAvatar.SECTIONS.TORSO][1]
	if not torso then return false end
	local dx, dy = self:getDrawPos(x, y)
	local rot = math.rad(self.owner:getAngleRotation()) + torso.images.rotOffset
	lg.draw(screen, math.round(dx + torso.xOff), math.round(dy + torso.yOff), rot, 1, 1, s.px, s.py)
	return true
end
U.origOutline = U.origOutline or playerAvatar.drawOutline
playerAvatar.drawOutline = function(self, x, y)
	if not drawOurs(self, x, y) then return U.origOutline(self, x, y) end
end
U.origTorso = U.origTorso or playerAvatar.drawTorso
playerAvatar.drawTorso = function(self, x, y)
	if not drawOurs(self, x, y) then return U.origTorso(self, x, y) end
end

---------------------------------------------------------------------------------------------- on the goons
-- every goon looks the same, but each has its own cell of one sheet, redrawn as it moves
local GCOLS = 8
local goonImage = lg.newCanvas(GS * GCOLS, GS * GCOLS, {format = "rgba8", dpiscale = 1, msaa = 0})
goonImage:setFilter("nearest", "nearest")
local goonQuads = {}
for i = 1, GCOLS * GCOLS do goonQuads[i] = lg.newQuad((i - 1) % GCOLS * GS, math.floor((i - 1) / GCOLS) * GS, GS, GS, GS * GCOLS, GS * GCOLS) end
local gone = lg.newCanvas(GS, GS, {format = "rgba8", dpiscale = 1, msaa = 0})
gone:setFilter("nearest", "nearest")
local function toSheet(sheet, size, cols, cell, picture)
	local col, row = (cell - 1) % cols, math.floor((cell - 1) / cols)
	lg.push("all")
	lg.origin() lg.setScissor() lg.setShader() lg.setColor(255, 255, 255, 255)
	lg.setCanvas(sheet) lg.setScissor(col * size, row * size, size, size) lg.clear(0, 0, 0, 0)
	lg.setBlendMode("replace", "premultiplied") lg.draw(picture, col * size, row * size)
	lg.pop()
	if U.shadows then U.shadows.sheet(sheet, size, cols, cell, picture) end
end
-- where a goon's spot is in its picture
local HX, HY = goonMeta.headX + (GS - S) / 2, goonMeta.headY + (GS - S) / 2
-- a dead goon is a ragdoll with a picture of its own: a cell of one big sheet, with its own two sprite batches
local RS, RCOLS = 120, 8
local corpseImage = lg.newCanvas(RS * RCOLS, RS * RCOLS, {format = "rgba8", dpiscale = 1, msaa = 0})
corpseImage:setFilter("nearest", "nearest")
local corpseQuads = {}
for i = 0, RCOLS * RCOLS - 1 do corpseQuads[i + 1] = lg.newQuad(i % RCOLS * RS, math.floor(i / RCOLS) * RS, RS, RS, RS * RCOLS, RS * RCOLS) end
local one = lg.newCanvas(RS, RS, {format = "rgba8", dpiscale = 1, msaa = 0})
one:setFilter("nearest", "nearest")

G.slots = G.slots or {}
G.last = G.last or setmetatable({}, {__mode = "k"})       -- goon -> how it was last drawn alive
G.cells = G.cells or 0
G.gen, G.live, G.bodies, G.used, G.carrying = (G.gen or 0) + 1, nil, setmetatable({}, {__mode = "k"}), {}, nil
local function releaseGoon(avatar)
	if cloth then cloth.release(avatar) end
	if wounds then wounds.release(avatar) end
	local e = G.slots[avatar]
	if not e then return end
	G.slots[avatar] = nil
	if e.cell then G.used[e.cell] = nil end
	pcall(e.pair.batch.deallocateSlot, e.pair.batch, e.slot)
	pcall(e.pair.shadow.deallocateSlot, e.pair.shadow, e.shadowSlot)
	pcall(avatar.removeShadowSpritebatch, avatar, e.pair.shadow)
end
-- made off one of the game's; order = where it goes among the others instead (then it hides nothing behind it either)
local function makeBatch(name, image, base, order)
	local b = render:initActorSpritebatch(name, image, 4, "dynamic", nil, base.resetPostDraw, base.fillWhenNecessary, base.alwaysActive, true)
	b:setDrawCallback(base:getDrawCallback())
	b:setShader(base:getShader())
	b:setWorldSortHeight(order or base:getWorldSortHeight())
	b:setWorldDepthWrite(not order and base:getWorldDepthWrite())
	b:increaseVisibility()
	return b
end
local function makePair(name, image, anim)
	local base, baseShadow = anim.spriteBatch, anim.shadowSpriteBatch
	local b = makeBatch(name, image, base)
	local sh, isNew = spriteBatchController:newSpriteBatch(name .. "_shadows", image, 4, "dynamic", baseShadow.depth, false, true, false, true)
	if isNew then sh:setShouldSortSprites(false) end
	sh:setDrawCallback(baseShadow:getDrawCallback())
	sh:increaseVisibility()
	if not anim.noFakeShadows then fakeShadows:addFakeShadowSpriteBatch(sh, game.fogOfWar) end
	-- the game's bodies have their own batch, drawn under everyone standing: a pair made off it goes there too
	local low = base.batchID == "player_dead"
	if low then b.worldOrder, b.SKIP_HEIGHT_DEDUCTOR = base.worldOrder, base.SKIP_HEIGHT_DEDUCTOR end
	return {batch = b, shadow = sh, image = image, low = low}
end
-- a new level has a new player avatar; the old batches go with the old level
local function goonBatches(anim)
	local level = game.playerActor and game.playerActor:getAvatar()
	if G.live and G.level == level then return true end
	if not (anim and anim.spriteBatch and anim.shadowSpriteBatch) then return false end
	for a in pairs(G.slots) do releaseGoon(a) end
	if G.level ~= level then
		G.last, G.bodies, G.cells, G.used, G.carrying = setmetatable({}, {__mode = "k"}), setmetatable({}, {__mode = "k"}), 0, {}, nil
	end
	G.live, G.carried, G.level = makePair("um_goon3d_" .. G.gen, goonImage, anim), makePair("um_goonrag3d_" .. G.gen, corpseImage, anim), level
	G.dead = nil                        -- made off the first body's own batch (floorPair)
	log("goon batches made")
	return true
end
local function isGoon(av) return U.enabled and av.owner ~= game.playerActor and rigFor(av.owner) ~= nil end

-- the pair lying bodies are drawn with; until the game has put a body in its corpse batch, the standing one
local function floorPair(av)
	if G.dead then return G.dead end
	local a = pictureAnim(av)
	if not (a and a.spriteBatch.batchID == "player_dead") then return G.carried end
	G.dead = makePair("um_goonbody3d_" .. G.gen, corpseImage, a)
	log("corpse batch made: bodies drawn under everyone standing")
	return G.dead
end

local function show(av, pair, picture, x, y, rot, hx, hy, alpha, height)
	local e = G.slots[av]
	if e and e.pair ~= pair then releaseGoon(av) e = nil end
	if not e then
		e = {pair = pair, slot = pair.batch:allocateSlot(), shadowSlot = pair.shadow:allocateSlot()}
		G.slots[av] = e
		av:addShadowSpritebatch(pair.shadow)
	end
	e.picture, e.hx, e.hy = picture, hx, hy
	pair.batch:setColor(255, 255, 255, 255 * alpha)
	pair.batch:updateSprite(e.slot, picture, x, y, rot, 1, 1, hx, hy)
	pair.shadow:updateSpriteInstant(e.shadowSlot, picture, x, y, rot, 1, 1, hx, hy)
	if U.shadows then U.shadows.sprite(pair.shadow, e.shadowSlot, pair.image, pair.low and 30 or nil) end
	pair.shadow:markAsActive()
	if pair.batch.worldPass then pair.batch:setSpriteHeight(e.slot, height or av.owner:getRenderHeight()) end
	pair.batch:markAsActive()
	return e
end

if gore then gore.host(makeBatch, G.gen) end
if wounds then wounds.host({draw3d = draw3d, makePair = makePair, show = show, release = releaseGoon, toSheet = toSheet}) end

if cloth then cloth.host({draw3d = draw3d, makePair = makePair, show = show, release = releaseGoon, toSheet = toSheet}) end

-- the pool of blood the game makes for a death is made where the goon stood; keep hold of it, to move it under the body
G.pools = G.pools or setmetatable({}, {__mode = "k"})
local function watchBlood(goon)
	if goon.um3dBlood == G.gen or not goon.makeBloodPool then return end
	goon.um3dMakeBloodPool = goon.um3dMakeBloodPool or goon.makeBloodPool
	goon.um3dBlood = G.gen
	goon.makeBloodPool = function(self, death, ...)
		local pool = self.um3dMakeBloodPool(self, death, ...)
		if pool and death then
			local list = G.pools[self] or {}
			G.pools[self] = list
			list[#list + 1] = {pool = pool, dx = math.random(-3, 3), dy = math.random(-3, 3)}
		end
		return pool
	end
end
local function placeBlood(goon, body)
	local list = G.pools[goon]
	if not list or (body.drawn and body.bled == #list) then return end
	local chest = body.rag.p.chest
	local x, y = -chest[1], chest[2]
	for _, b in ipairs(list) do
		b.pool:setPos(x + b.dx, y + b.dy)
		b.pool:setSpillOrigin(x, y)
		if b.pool.updateSprite and b.pool.spriteBatch then b.pool:updateSprite() end
	end
	body.bled = #list
end

-- which way the killing blow pushes, on the screen
local function pushDirection(goon, x, y)
	local explosion = actor.DAMAGE_TYPE and goon.lastDamageType == actor.DAMAGE_TYPE.EXPLOSION
	local from = goon._attacker
	if not from and not goon.dead and game.playerActor then      -- knocked out by hand: away from whoever stands right there
		local px, py = game.playerActor:getPos()
		if (px - x) ^ 2 + (py - y) ^ 2 < 48 * 48 then from = game.playerActor end
	end
	if from and from ~= goon and from.getPos and not explosion then
		local ax, ay = from:getPos()
		local dx, dy = x - ax, y - ay
		local l = math.sqrt(dx * dx + dy * dy)
		if l > 1 then return dx / l, dy / l end
	end
	local angle = goon.impactAngle
	if angle then return -math.cos(angle), -math.sin(angle) end
	return 0, 0
end

-- the walls and furniture around a spot, from the game's physics world, in the bodies' coordinates (x = -world x)
local REACH = 70
local function hasBit(value, flag) return flag ~= nil and math.floor(value / flag) % 2 == 1 end
local function solidsAround(x, y, freeX, freeY)
	local around = {polys = {}, circles = {}, anchor = {-freeX, freeY}}
	local function add(...)
		local w, out = {...}, {}
		for i = 1, #w, 2 do out[i], out[i + 1] = -w[i], w[i + 1] end
		around.polys[#around.polys + 1] = out
	end
	local cats = world.PHYS_CATEGORIES
	game.worldObject:getPhysics():queryBoundingBox(x - REACH, y - REACH, x + REACH, y + REACH, function(fixture)
		local category = fixture:getFilterData()
		local body = fixture:getBody()
		if fixture:isSensor() or body:getType() == "dynamic" or not (hasBit(category, cats.WALL) or hasBit(category, cats.OBJECT)) then return true end
		local shape = fixture:getShape()
		local kind = shape:getType()
		if kind == "polygon" then
			add(body:getWorldPoints(shape:getPoints()))
		elseif kind == "circle" then
			local cx, cy = body:getWorldPoint(shape:getPoint())
			around.circles[#around.circles + 1] = {-cx, cy, shape:getRadius()}
		else            -- a line: make it two pixels thick
			local pts = {body:getWorldPoints(shape:getPoints())}
			for i = 1, #pts - 3, 2 do
				local x1, y1, x2, y2 = pts[i], pts[i + 1], pts[i + 2], pts[i + 3]
				local l = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
				if l > 0.01 then
					local nx, ny = (y2 - y1) / l, (x1 - x2) / l
					add(x1 + nx, y1 + ny, x2 + nx, y2 + ny, x2 - nx, y2 - ny, x1 - nx, y1 - ny)
				end
			end
		end
		return true
	end)
	return around
end

---------------------------------------------------------------------------------------------- knockback by the shot
-- Visual only: we listen to what the game's bullets do and move the drawn body. All pellets of one shot count once
G.shot = G.shot or setmetatable({}, {__mode = "k"})      -- goon -> the latest shot that reached him
G.bullets = G.bullets or {}                              -- bullets in the air
local SAME_SHOT = 0.05

-- a bullet as we found it: the game reuses the objects, so what we need is copied
local function bulletInfo(b)
	local w = b.weapon
	local per, full = Knock.base(w and w.id, b.ammoTypeData and b.ammoTypeData.id, w and w.damage)
	local nx, ny = b.xNormal or 0, b.yNormal or 0
	local l = math.sqrt(nx * nx + ny * ny)
	if l < 1e-6 then nx, ny, l = 0, -1, 1 end
	local mom = Knock.momentum(w and w.id, b.ammoTypeData and b.ammoTypeData.id)
	local pellets = math.max(1, math.floor(full / math.max(per, 1) + 0.5))
	return {b = b, weapon = w, firer = b.firer, per = mom, full = mom * pellets, nx = nx / l, ny = ny / l,
		sx = b.shootX or b.x, sy = b.shootY or b.y, t = love.timer.getTime(), done = {}}
end
-- this bullet (one pellet) reached this goon
local function shotHit(goon, e)
	local rec = G.shot[goon]
	if not (rec and rec.weapon == e.weapon and rec.firer == e.firer and math.abs(e.t - rec.t) < SAME_SHOT) then
		rec = {weapon = e.weapon, firer = e.firer, t = e.t, total = 0, given = 0, seen = {}}
		G.shot[goon] = rec
	end
	if rec.seen[e.b] == e.t or rec.seen[e.b] == true then return end
	rec.seen[e.b] = true
	rec.total = math.min(e.full, rec.total + e.per)
	-- where its line passes him
	local gx, gy = goon:getPos()
	local body = G.bodies and G.bodies[goon]
	if body then
		local c = body.rag.p.chest
		gx, gy = -c[1], c[2]
	end
	local along = (gx - e.sx) * e.nx + (gy - e.sy) * e.ny
	rec.x, rec.y, rec.dx, rec.dy = e.sx + e.nx * along, e.sy + e.ny * along, e.nx, e.ny
end
-- give a body what it has not yet had of the shot (ragdolls live at x = -world x)
local function throwBody(goon, body)
	local rec = G.shot[goon]
	if not rec or rec.total <= rec.given then return end
	Ragdoll.impulse(body.rag, -rec.x, rec.y, -rec.dx, rec.dy, rec.total - rec.given, rec.total)
	rec.given = rec.total
	body.drawn, body.moved = false, nil
end
-- for other code (bullet holes and the like): push a goon's body at a point on the floor, in world coordinates, with
-- the direction the hit travels; momentum from U.momentum (game px/s). Wakes a settled body. false if he has none.
-- Pellets may be given one by one without `total`: those within 0.05 s are added up as one shot
U.momentum = Knock.momentum
function U.impulse(goon, x, y, nx, ny, momentum, total)
	local body = G.bodies and G.bodies[goon]
	if not body then return false end
	if not total then
		local now = love.timer.getTime()
		if not body.volley or now - body.volley.t > SAME_SHOT then body.volley = {t = now, sum = 0} end
		body.volley.sum = body.volley.sum + momentum
		total = body.volley.sum
	end
	Ragdoll.impulse(body.rag, -x, y, -nx, ny, momentum, total)
	body.drawn, body.moved = false, nil
	return true
end

---------------------------------------------------------------------------------------------- explosions
G.blasts = G.blasts or {}
local BLAST_REACH, BLAST_KEEP = 260, 0.6         -- the grenade hurts out to 350; a body is only moved this near
-- is there a wall between the blast and him
local function screened(x1, y1, x2, y2)
	local hit = false
	local cats = world.PHYS_CATEGORIES
	game.worldObject:getPhysics():rayCast(x1, y1, x2, y2, function(fixture)
		local body = fixture:getBody()
		if not fixture:isSensor() and body:getType() ~= "dynamic" and hasBit(fixture:getFilterData(), cats.WALL) then
			hit = true
			return 0
		end
		return 1
	end)
	return hit
end
if cloth then cloth.walled = function(...) local ok, w = pcall(screened, ...) return ok and w end end
local function blastBody(goon, body, blast)
	body.blasted = body.blasted or setmetatable({}, {__mode = "k"})
	if body.blasted[blast] then return end
	body.blasted[blast] = true
	local p = body.rag.p.pelvis
	local gx, gy = -p[1], p[2]
	local d = math.sqrt((gx - blast.x) ^ 2 + (gy - blast.y) ^ 2)
	if d >= BLAST_REACH then return end
	local ok, wall = pcall(screened, blast.x, blast.y, gx, gy)
	if ok and wall then return end
	Ragdoll.blast(body.rag, -blast.x, blast.y, 1 - d / BLAST_REACH)
	body.drawn, body.moved = false, nil
end
local function trackBlasts()
	local now = love.timer.getTime()
	for i = #G.blasts, 1, -1 do
		local blast = G.blasts[i]
		for goon, body in pairs(G.bodies or {}) do
			if not goon.carried and (goon.dead or goon.unconscious) then blastBody(goon, body, blast) end
		end
		if now - blast.t > BLAST_KEEP then table.remove(G.blasts, i) end
	end
end
if game.createEffect then
	U.orig_createEffect = U.orig_createEffect or game.createEffect
	game.createEffect = function(name, x, y, ...)
		if U.enabled and name == "grenade_explosion" then G.blasts[#G.blasts + 1] = {x = x, y = y, t = love.timer.getTime()} end
		return U.orig_createEffect(name, x, y, ...)
	end
end
-- the other pellets of the shot that brought him down fly past where he stood
local function restOfShot(goon)
	local rec = G.shot[goon]
	if not rec then return end
	local gx, gy = goon:getPos()
	for _, e in ipairs(G.bullets) do
		if e.weapon == rec.weapon and e.firer == rec.firer and math.abs(e.t - rec.t) < SAME_SHOT and e.firer ~= goon then
			local rx, ry = gx - e.sx, gy - e.sy
			if rx * e.nx + ry * e.ny > 0 and math.abs(rx * e.ny - ry * e.nx) < 10 then shotHit(goon, e) end
		end
	end
end
local function segmentNear(x, y, x1, y1, x2, y2)
	local dx, dy = x2 - x1, y2 - y1
	local l = dx * dx + dy * dy
	local k = l > 0 and math.max(0, math.min(1, ((x - x1) * dx + (y - y1) * dy) / l)) or 0
	return (x - x1 - dx * k) ^ 2 + (y - y1 - dy * k) ^ 2
end
-- once a frame: bullets crossing a body on the floor. The game has no hits on those, so it takes the player aiming
-- at it (cursor on the body), or another pellet of a shot that already reached it
local function trackBullets()
	local now = love.timer.getTime()
	for i = #G.bullets, 1, -1 do
		local e = G.bullets[i]
		local b = e.b
		local reused = (b.shootX or e.sx) ~= e.sx or (b.shootY or e.sy) ~= e.sy
		local x, y = b.x, b.y
		if not reused and x then
			local x1, y1 = e.lx or e.sx, e.ly or e.sy
			for goon, body in pairs(G.bodies or {}) do
				if not wounds and not e.done[goon] and not goon.carried and (goon.dead or goon.unconscious) and e.firer ~= goon then
					local p = body.rag.p
					local near = false
					for _, name in ipairs({"pelvis", "chest", "head", "knL", "knR"}) do
						if segmentNear(-p[name][1], p[name][2], x1, y1, x, y) < 81 then near = true break end
					end
					if near then
						e.done[goon] = true
						local rec = G.shot[goon]
						local same = rec and rec.weapon == e.weapon and rec.firer == e.firer and math.abs(e.t - rec.t) < 0.6
						local aimed = false
						if not same and e.firer == game.playerActor and camera and camera.mousePosition then
							local mx, my = camera:mousePosition()
							aimed = segmentNear(mx, my, -p.pelvis[1], p.pelvis[2], -p.head[1], p.head[2]) < 18 * 18
						end
						if same or aimed then
							shotHit(goon, e)
							throwBody(goon, body)
						end
					end
				end
			end
		end
		if reused or not x or now - e.t > 1 or (now - e.t > 0.15 and x == e.lx and y == e.ly) then
			table.remove(G.bullets, i)
		else
			e.lx, e.ly = x, y
		end
	end
end
if game.addBullet then
	U.orig_addBullet = U.orig_addBullet or game.addBullet
	game.addBullet = function(b, ...)
		if U.enabled then
			try("noting a bullet", function()
				if b.weapon and #G.bullets < 200 then G.bullets[#G.bullets + 1] = bulletInfo(b) end
			end)
		end
		return U.orig_addBullet(b, ...)
	end
else
	log("knockback: the game has no addBullet; no knockback on bodies already down")
end
local function watchShots(goon)
	if goon.um3dShot == G.gen or not goon.onHitBullet then return end
	goon.um3dOrigOnHitBullet = goon.um3dOrigOnHitBullet or goon.onHitBullet
	goon.um3dShot = G.gen
	goon.onHitBullet = function(self, b, ...)
		if U.enabled and b then
			try("noting a hit", function()
				shotHit(self, bulletInfo(b))
				local body = G.bodies and G.bodies[self]
				if body then throwBody(self, body) end
			end)
		end
		return self.um3dOrigOnHitBullet(self, b, ...)
	end
end

-- a thrown knife kills slowly. The game hands takeDamage the knife itself as what did it (class throwing_knife); note it
-- and where it was thrown from
local function watchKnife(goon)
	if goon.um3dKnifeGen == G.gen or not goon.takeDamage then return end
	goon.um3dOrigTakeDamage = goon.um3dOrigTakeDamage or goon.takeDamage
	goon.um3dKnifeGen = G.gen
	goon.takeDamage = function(self, damage, damageType, attacker, inflictor, ...)
		local knife = inflictor and inflictor.class == "throwing_knife"
		if U.enabled then
			local from = knife and attacker and attacker.getPos and attacker
			if knife and from then
				local x, y = from:getPos()
				self.um3dKnife = {x = x, y = y}
			else
				self.um3dKnife = knife and {} or nil          -- anything later is what killed him
			end
		end
		return self.um3dOrigTakeDamage(self, damage, damageType, attacker, inflictor, ...)
	end
end

-- the ragdoll of a goon that just went down: it starts as the pose last drawn, at the same spot
local function newBody(goon, anim)
	local last = G.last[goon]
	local standing = last ~= nil
	local rig = rigFor(goon)
	if not last then            -- went down unseen, or was already down when the level loaded
		local x, y = goon:getPos()
		last = {x = x, y = y, rot = math.rad(goon:getAngleRotation()) + (anim and anim.images and anim.images.rotOffset or 0), hx = HX, hy = HY,
			matrices = matricesOf(rig, K.fromMatrices(rig.S, rig.base.idle[1]))}
	end
	-- the round that kills goes into him as he stood
	if wounds and standing then
		try("the last wound", wounds.update, goon, rig, {x = last.x, y = last.y, rot = last.rot, px = last.hx, py = last.hy, size = GS}, last.matrices, nil)
	end
	local dx, dy = 0, 0
	if standing then dx, dy = pushDirection(goon, last.x, last.y) end
	local explosion = actor.DAMAGE_TYPE and goon.lastDamageType == actor.DAMAGE_TYPE.EXPLOSION
	local rec = G.shot[goon]
	local shot = standing and goon.dead and rec and love.timer.getTime() - rec.t < 0.5 and not explosion
	-- a shot or a blast moves him by its own rules (below); anything else (a blade, a club) as before
	local knife = standing and goon.dead and goon.um3dKnife
	if knife then
		shot = false
		if knife.x then
			local kx, ky = last.x - knife.x, last.y - knife.y
			local l = math.sqrt(kx * kx + ky * ky)
			if l > 1 then dx, dy = kx / l, ky / l end
		end
	end
	if shot or explosion then dx, dy = 0, 0 end
	local c, s = math.cos(last.rot), math.sin(last.rot)
	local ux, uy = c * dx + s * dy, -s * dx + c * dy             -- the push in the sprite's ground plane
	local gx, gy = goon:getPos()
	local rag = Ragdoll.new(rig.meta, last.matrices, knife and {0, 0} or {-ux, uy}, nil, goon.dead and "dead" or "out")
	local r, t = toWorld(last.x, last.y, last.rot, last.hx, last.hy, GS)
	Ragdoll.reframe(rag, r, t)
	local ok, around = pcall(solidsAround, last.x, last.y, gx, gy)
	if ok then Ragdoll.setSolids(rag, around) else log("no collision for a body: " .. tostring(around)) end
	local cx, cy, z = Ragdoll.middle(rag)
	rag.z0 = math.max(z, 8)
	local body = {rig = rig, rag = rag}
	if knife then
		-- no throw from a knife: the small jerk of it, and the long struggle
		try("a knife", function() Ragdoll.die(rag, {dx = -dx, dy = dy, m = 3, knife = true, headshot = goon.headshot and true or false, way = "sack"}) end)
	elseif shot then
		try("knockback", function()
			restOfShot(goon)
			-- how far off his middle the shot passed, to his left = +
			local look = math.rad(goon:getAngleRotation())
			local offset = (rec.x - last.x) * math.sin(look) - (rec.y - last.y) * math.cos(look)
			Ragdoll.die(rag, {dx = -rec.dx, dy = rec.dy, m = rec.total, offset = offset, vx = -(last.vx or 0), vy = last.vy or 0,
				headshot = goon.headshot and true or false, zone = wounds and wounds.zone(goon) or nil})
			rec.given = rec.total
		end)
	elseif standing and explosion then
		try("blast", function()
			local now, hit = love.timer.getTime(), false
			for _, blast in ipairs(G.blasts) do
				if now - blast.t < BLAST_KEEP then blastBody(goon, body, blast) hit = true end
			end
			if not hit and goon.impactAngle then                      -- a blast we did not see: from where the game says
				local x, y = last.x + math.cos(goon.impactAngle) * 40, last.y + math.sin(goon.impactAngle) * 40
				Ragdoll.blast(rag, -x, y, 0.6)
			end
		end)
	end
	-- no last moments for one already down
	if goon.dead and not standing then Ragdoll.limp(rag) end
	if not standing then
		while not rag.done do Ragdoll.update(rag, 0.05) end
		cx, cy = Ragdoll.middle(rag)
		body.fade = 1                                     -- found lying: nothing to fade from
	end
	G.cells = G.cells % (RCOLS * RCOLS) + 1
	body.cell, body.cx, body.cy = G.cells, math.floor(cx + 0.5), math.floor(cy + 0.5)
	return body
end

-- the player's own matrices in the bodies' coordinates, so he can hide what of a carried body is under him
local function occluder(cx, cy)
	local place, m = U.place, U.playerMatrices
	if not (place and m) then return nil end
	local r, t = toWorld(place.x, place.y, place.rot, place.px, place.py, PS)
	local out = {}
	for b = 1, #m do
		local a = m[b]
		local o = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
		for row = 0, 2 do
			for col = 0, 3 do o[row * 4 + col + 1] = r[row * 3 + 1] * a[col + 1] + r[row * 3 + 2] * a[4 + col + 1] + r[row * 3 + 3] * a[8 + col + 1] end
			o[row * 4 + 4] = o[row * 4 + 4] + t[row + 1]
		end
		o[4], o[8] = o[4] - cx, o[8] - cy
		out[b] = o
	end
	return out
end

local function drawBody(body, carried)
	local rag = body.rag
	-- a man going down takes on the lying shades over FADE seconds; off the shoulder he does so again
	body.fade = carried and 0 or math.min(1, (body.fade or 0) + love.timer.getDelta() / 0.6)
	Ragdoll.update(rag, love.timer.getDelta())
	local m = Ragdoll.matrices(rag)
	local cx, cy, z = Ragdoll.middle(rag)
	cx, cy = math.floor(cx + 0.5), math.floor(cy + 0.5)
	body.cx, body.cy = cx, cy
	if cloth and body.goon then try("loose gear", cloth.update, body.goon, body.rig, nil, m, body) end
	for b = 1, #m do m[b][4], m[b][8] = m[b][4] - cx, m[b][8] - cy end      -- keep the body in the middle of its picture
	for b = #m + 1, NB do m[b] = identity[b] end
	local hide = carried and occluder(cx, cy)
	local wound = wounds and body.goon and wounds.draw(body.goon)
	if cloth and body.goon then wound = cloth.wrap(body.goon, wound, m, cx, cy) end
	draw3d(m, one, body.rig.model, RS, math.max(2, meta.midHeight * math.min(z, rag.z0) / rag.z0), {down = body.fade, occluder = hide and {hide, operator}, wound = wound})
	toSheet(corpseImage, RS, RCOLS, body.cell, one)
	body.drawn = rag.done and (carried or body.fade == 1) and not (cloth and body.goon and cloth.busy(body.goon))
end

---------------------------------------------------------------------------------------------- carried bodies
local function ease(x) x = math.max(0, math.min(1, x)) return x * x * (3 - 2 * x) end
-- where the body is held, from the player's pose: belly over the right shoulder, legs down his front
local function carryPins(body, lift)
	local place, pose = U.place, U.playerPose
	if not (place and pose) then return nil end
	local r, t = toWorld(place.x, place.y, place.rot, place.px, place.py, PS)
	local S = rigs.player.S
	local at = K.fk(S, pose)
	local sh = at[S.i["UpperArm.R"]]
	local function spot(f, right, z)
		local q = K.turn(r, {sh[1] - right, sh[2] - f, sh[3] + z})
		return {q[1] + t[1], q[2] + t[2], q[3] + t[3]}
	end
	local want = {
		pelvis = {spot(2.5, -1, 5), 1}, hipL = {spot(2, 2, 4), 1}, hipR = {spot(2, -4, 4), 1},
		knL = {spot(12, 2, -1), 0.15}, knR = {spot(12, -5, -1), 0.15}, chest = {spot(-9, -1, 2), 0.12}, head = {spot(-16, 0, -6), 0.03},
	}
	local pins = {}
	local u = ease(lift)
	for name, w in pairs(want) do
		local p = K.lerp(body.from[name], w[1], u)
		p[3] = p[3] + math.sin(u * math.pi) * 3
		pins[name] = {p[1], p[2], p[3], w[2] * (w[2] < 1 and u or 1)}
	end
	return pins
end

-- the hover and pick-up area of a body: around the body as it is drawn, not the game's box off its corner
local function watchBox(goon)
	if goon.um3dBoxGen == G.gen or not goon.getMouseBoundingBox then return end
	goon.um3dOrigBox = goon.um3dOrigBox or goon.getMouseBoundingBox
	goon.um3dBoxGen = G.gen
	goon.getMouseBoundingBox = function(self)
		local b = G.bodies and G.bodies[self]
		if b and not self.carried and (self.dead or self.unconscious) then return -b.cx - 18, b.cy - 18, 36, 36 end
		return self.um3dOrigBox(self)
	end
end

local INHAND = {}
for b = GUNBONE, NB do INHAND[#INHAND + 1] = b end
local function drawGoon(self, plain)
	local goon = self.owner
	local anim = pictureAnim(self)
	if not goonBatches(anim) then return end
	try("watching the blood", watchBlood, goon)
	try("watching for shots", watchShots, goon)
	try("watching for knives", watchKnife, goon)
	if wounds then try("watching for wounds", wounds.watch, goon) end
	try("the body's hover box", watchBox, goon)
	if goon.dead or goon.unconscious then
		local body = G.bodies[goon]
		if not body then
			body = newBody(goon, anim)
			G.bodies[goon] = body
		end
		if goon.dead and Ragdoll.slacken(body.rag) then body.drawn, body.moved = false, nil end      -- killed while out
		body.goon = goon
		if wounds then try("wounds on a body", wounds.update, goon, body.rig, nil, nil, body) end
		if gore then try("bleeding", wounds.bleed, goon, nil, love.timer.getDelta(), body) end
		if goon.carried then
			if not body.from then
				G.carrying, body.lift = goon, 0
				body.from = {}
				for name, p in pairs(body.rag.p) do body.from[name] = {p[1], p[2], p[3]} end
			end
			body.lift = math.min(1, body.lift + love.timer.getDelta() / 0.8)
			Ragdoll.setSolids(body.rag, nil)
			local pins = carryPins(body, body.lift)
			if pins then Ragdoll.pin(body.rag, pins) end
			body.drawn, body.moved = false, nil
			drawBody(body, true)
			show(self, G.carried, corpseQuads[body.cell], -body.cx, body.cy, 0, RS / 2, RS / 2, 1, game.playerActor:getRenderHeight() + 4)
		else
			if body.from then                        -- put down or thrown: it falls from where it hangs
				body.from = nil
				if G.carrying == goon then G.carrying = nil end
				Ragdoll.pin(body.rag, nil)
				local px, py = game.playerActor:getPos()
				local ok, around = pcall(solidsAround, -body.cx, body.cy, px, py)
				if ok then Ragdoll.setSolids(body.rag, around) end
				body.drawn = false
				G.pools[goon] = nil                  -- the blood stays where it was spilled
			end
			if not body.rag.done then body.drawn, body.moved = false, nil end      -- what it lay on went away
			if not body.drawn then drawBody(body) end
			-- settled: the game's own spot for the body (prompts, picking up, hovering) is put where it lies
			if body.drawn then
				local p, q = body.rag.p.pelvis, body.rag.p.chest
				if not body.moved then
					body.moved = true
					if goon.setPos then goon:setPos(-(p[1] + q[1]) / 2, (p[2] + q[2]) / 2) end
					body.gx, body.gy = goon:getPos()
				else
					local gx, gy = goon:getPos()
					if (gx - body.gx) ^ 2 + (gy - body.gy) ^ 2 > 12 * 12 then      -- the game moved it: the body goes along
						Ragdoll.reframe(body.rag, K.ID, {-(gx - body.gx), gy - body.gy, 0})
						body.gx, body.gy = gx, gy
						G.pools[goon] = nil
						drawBody(body)
					end
				end
			end
			try("placing the blood", placeBlood, goon, body)
			show(self, floorPair(self), corpseQuads[body.cell], -body.cx, body.cy, 0, RS / 2, RS / 2, 1)
		end
	else
		if G.bodies[goon] then Ragdoll.remove(G.bodies[goon].rag) G.bodies[goon] = nil if G.carrying == goon then G.carrying = nil end end
		local ax, ay, rot
		if anim then
			ax, ay, rot = anim.x, anim.y, anim.rot + anim.images.rotOffset
		else                                    -- nothing placed: the goon's own spot
			ax, ay = goon:getPos()
			rot = math.rad(goon:getAngleRotation())
		end
		local e = G.slots[self]
		local cell = e and e.cell
		if not cell then
			for i = 1, GCOLS * GCOLS do if not G.used[i] then cell = i break end end
			if not cell then say("more than " .. GCOLS * GCOLS .. " goons in view: some share a picture") end
			cell = cell or 1
		end
		local place = {x = ax, y = ay, rot = rot, px = HX, py = HY, size = GS}
		local rig = rigFor(goon)
		local pose, name, st = drive(goon, self, rig, place, plain and {name = "actor_unarmed_idle"} or U.forceGoon)
		local m, held, at = matricesOf(rig, pose)
		if wounds then try("wounds", wounds.update, goon, rig, place, m, nil) end
		if gore then try("recoil", wounds.recoil, goon, m, love.timer.getDelta(), INHAND) end
		if gore then try("bleeding", wounds.bleed, goon, m, love.timer.getDelta(), nil, function() return toWorld(ax, ay, rot, HX, HY, GS) end) end
		local wound = wounds and wounds.draw(goon)
		if cloth then
			try("loose gear", cloth.update, goon, rig, place, m, nil)
			wound = cloth.wrap(goon, wound, m)
		end
		draw3d(m, gone, rig.model, GS, nil, {held = held, wound = wound})
		toSheet(goonImage, GS, GCOLS, cell, gone)
		e = show(self, G.live, goonQuads[cell], ax, ay, rot, HX, HY, anim and anim.alpha or 1)
		e.cell, G.used[cell] = cell, true
		e.name = name
		-- where its neck is in the world, for a hand that reaches for it
		local n = at[rig.S.i["Neck"]]
		local c, s = math.cos(rot), math.sin(rot)
		local qx, qy = GS / 2 - n[1] - HX, GS / 2 + n[2] - HY
		st.neck = {ax + c * qx - s * qy, ay + s * qx + c * qy, n[3]}
		local was, now = G.last[goon], love.timer.getTime()
		local vx, vy = 0, 0
		if was and was.t and now > was.t and now - was.t < 0.2 then
			local k = 1 / (now - was.t)
			vx, vy = ((ax - was.x) * k + was.vx) / 2, ((ay - was.y) * k + was.vy) / 2
			if vx * vx + vy * vy > 200 * 200 then vx, vy = 0, 0 end        -- he was moved, not walking
		end
		G.last[goon] = {x = ax, y = ay, rot = rot, hx = HX, hy = HY, matrices = m, t = now, vx = vx, vy = vy}
	end
end

-- goons use the same avatar class as the player: playerAvatar (the wrapper above passes them through to the game)
local playerOnly = playerAvatar.draw
playerAvatar.draw = function(self, x, y)
	playerOnly(self, x, y)
	if self.owner == game.playerActor then
		try("following the bullets", trackBullets)
		try("following the explosions", trackBlasts)
		if dropped then try("dropped guns", dropped) end
		if gore then try("blood", gore.frame, self.owner, pictureAnim(self), love.timer.getDelta()) end
	end
	if not isGoon(self) then return end
	local depth = lg.getStackDepth()
	local ok, err = pcall(drawGoon, self)
	if not ok then                                  -- try again standing; never give up on the others
		while lg.getStackDepth() > depth do lg.pop() end
		U.goonError = err
		say("goon draw (" .. tostring(self.owner.animVar) .. "): " .. tostring(err))
		ok, err = pcall(drawGoon, self, true)
		if not ok then
			while lg.getStackDepth() > depth do lg.pop() end
			say("goon sprites shown (" .. tostring(self.owner.animVar) .. "): " .. tostring(err))
			releaseGoon(self)
		end
	end
	if wounds then
		if cloth then cloth.mask(self.owner) end                 -- a severed part does not keep a hat that is gone
		try("severed pieces", wounds.pieces, self, pictureAnim(self))
		if cloth then cloth.mask() end
	end
	if cloth then try("fallen gear", cloth.objects, self, pictureAnim(self)) end
	if G.slots[self] then                           -- our picture is up: the game's sprites are shrunk away
		for _, a in ipairs(animsOf(self)) do try("hiding a goon's sprites", hide, a) end
	else
		say("goon sprites shown: no picture yet (" .. tostring(self.owner.animVar) .. ")")
	end
end
U.goonError = nil
-- the body painted outside the batches (highlights): ours for goons too
for _, name in ipairs({"drawOutline", "drawTorso"}) do
	local before = playerAvatar[name]
	playerAvatar[name] = function(self, x, y)
		local e = G.slots[self]
		if not e or not isGoon(self) then return before(self, x, y) end
		local torso = self.curAnimObjs[playerAvatar.SECTIONS.TORSO][1]
		local dx, dy = self:getDrawPos(x, y)
		local body = (e.pair == G.dead or e.pair == G.carried) and G.bodies[self.owner]
		if body then
			-- exactly where the body's picture is, however far that is from the goon's own spot
			local gx, gy = self.owner:getDrawPosition()
			lg.draw(corpseImage, e.picture, math.round(dx - gx - body.cx), math.round(dy - gy + body.cy), 0, 1, 1, RS / 2, RS / 2)
		else
			local rot = math.rad(self.owner:getAngleRotation()) + (torso and torso.images.rotOffset or 0)
			lg.draw(goonImage, e.picture, math.round(dx + (torso and torso.xOff or 0)), math.round(dy + (torso and torso.yOff or 0)), rot, 1, 1, e.hx, e.hy)
		end
	end
end
-- when the game takes a goon's sprites away (out of view, dead, level over), ours go too
for _, name in ipairs({"leaveVisibilityRange", "clearAllSprites", "remove"}) do
	U["orig_" .. name] = U["orig_" .. name] or playerAvatar[name]
	local orig = U["orig_" .. name]
	playerAvatar[name] = function(self, ...)
		releaseGoon(self)
		return orig(self, ...)
	end
end

---------------------------------------------------------------------------------------------- previews
-- a sheet of pictures of animations, seen as in the game: rows = names, columns = moments. For checking by eye
function U.sheet(who, names, file, moments, extra)
	moments = moments or {0, 0.25, 0.5, 0.75, 1}
	local rig = rigs[who]
	local out = lg.newCanvas(PS * #moments, PS * #names, {format = "rgba8", dpiscale = 1, msaa = 0})
	local pic = lg.newCanvas(PS, PS, {format = "rgba8", dpiscale = 1, msaa = 0})
	lg.push("all") lg.origin() lg.setScissor() lg.setCanvas(out) lg.clear(0, 0, 0, 0) lg.pop()
	local errors = {}
	for row, name in ipairs(names) do
		for col, p in ipairs(moments) do
			local ok, err = pcall(function()
				local c = {S = rig.S, base = rig.base, name = name, p = p, t = p * 1.3, phase = p, speed = extra and extra.speed or (name:find("walk") and 40 or 0),
					turn = 0, target = extra and extra.target}
				local m, held = matricesOf(rig, acts.pose(c))
				draw3d(m, pic, rig.model, PS, nil, {held = held})
			end)
			if ok then
				lg.push("all") lg.origin() lg.setScissor() lg.setShader() lg.setColor(255, 255, 255, 255)
				lg.setCanvas(out) lg.draw(pic, (col - 1) * PS, (row - 1) * PS) lg.pop()
			else
				errors[#errors + 1] = name .. ": " .. tostring(err)
				break
			end
		end
		lg.push("all") lg.origin() lg.setScissor() lg.setShader() lg.setColor(255, 255, 0, 255) lg.setCanvas(out)
		pcall(lg.print, name, 2, (row - 1) * PS + 1)
		lg.pop()
	end
	out:newImageData():encode("png", file)
	return table.concat(errors, "\n")
end

-- with an empty um3d_selftest in the save folder, write a small sheet there as soon as the mod loads
local marker = io.open(lfs.getSaveDirectory() .. "/um3d_selftest", "rb")
if marker then
	marker:close()
	local ok, err = pcall(U.sheet, "player", {"player_unarmed_idle", "player_p89_aim", "player_mp5_walk"}, "um3d_idle.png")
	log("selftest " .. (ok and "written " .. err or "FAILED: " .. tostring(err)))
end

---------------------------------------------------------------------------------------------- capture (dev only)
-- For the clothing studio's parity check (studio/lib/parity.py): with a um3d_capture.lua in the save folder, draw the
-- outfits it lists with the real shaders into PNGs there, once, as soon as the mod loads. No such file: nothing happens.
--   return {prefix = "um3d_cap_", jobs = {{outfit = "gideon",       -- the installed outfit, drawn standing idle, 64 px
--     name, size, mid, down (0..1, bodies' shades), bones = {23 x 16 numbers}, debug = true (also the raw buffers),
--     mesh = "x.bin", index = "x.idx" (files in the save folder instead of the installed ones), look = {as outfits.lua}}}}
local function capture(request)
	local save = lfs.getSaveDirectory()
	local chunk = assert(loadstring(request, "um3d_capture"))
	setfenv(chunk, {})
	local req = chunk()
	local prefix, done, failed = req.prefix or "um3d_cap_", 0, 0
	local report, loaded = {}, {}
	local function fromSave(name)
		local f = assert(io.open(save .. "/" .. name, "rb"), "no " .. name .. " in the save folder")
		local data = f:read("*a") f:close()
		return data
	end
	local function one(job)
		local name = job.name or job.outfit
		local look = job.look or assert(outfits and outfits.looks[job.outfit], "no look for " .. tostring(job.outfit))
		local mesh, index = "outfits/" .. job.outfit .. ".bin", "outfits/" .. job.outfit .. ".idx"
		local read, model = U.read, nil
		if job.mesh then
			mesh, index = job.mesh, job.index
			U.read = function(n)
				if n == "data/" .. job.mesh or n == "data/" .. job.index then return fromSave(n:sub(6)) end
				return read(n)
			end
		end
		local key = not job.look and mesh .. "|" .. index
		model = key and loaded[key]
		local ok, err = true, nil
		if not model then ok, err = pcall(function() model = loadModel(mesh, "outfits/matid.png", look.ramps, {}, look, index) end) end
		U.read = read
		assert(ok, err)
		if key then loaded[key] = model end
		local bones = job.bones
		if not bones then
			bones = matricesOf(rigs.player, acts.pose({S = rigs.player.S, base = rigs.player.base, name = "actor_unarmed_idle",
				p = 0, t = 0, phase = 0, speed = 0, turn = 0}))
		end
		for b = #bones + 1, NB do bones[b] = identity[b] end
		local size = job.size or S
		local pic = canvas(size)
		draw3d(bones, pic, model, size, job.mid, {down = job.down})
		pic:newImageData():encode("png", prefix .. name .. ".png")
		if job.debug then
			for _, key in ipairs({"small0", "small1", "info"}) do
				assert(lfs.write(prefix .. name .. "." .. key, sizes[size][key]:newImageData():getString()))
			end
		end
		if not key and model.mesh then model.mesh:release() model.matImage:release() end       -- dozens of bodies otherwise
	end
	for _, job in ipairs(req.jobs) do
		local ok, err = pcall(one, job)
		if ok then done = done + 1
		else
			failed = failed + 1
			report[#report + 1] = tostring(job.name or job.outfit) .. ": " .. tostring(err)
		end
	end
	local line = "capture: " .. done .. " written, " .. failed .. " failed"
	lfs.write(prefix .. "done.txt", line .. "\n" .. table.concat(report, "\n"))
	log(line .. (report[1] and " (" .. report[1] .. ")" or ""))
end
local request = io.open(lfs.getSaveDirectory() .. "/um3d_capture.lua", "rb")
if request then
	local text = request:read("*a")
	request:close()
	os.remove(lfs.getSaveDirectory() .. "/um3d_capture.lua")          -- once
	local depth = lg.getStackDepth()
	local ok, err = pcall(capture, text)
	while lg.getStackDepth() > depth do lg.pop() end
	if not ok then log("capture FAILED: " .. tostring(err)) end
end
