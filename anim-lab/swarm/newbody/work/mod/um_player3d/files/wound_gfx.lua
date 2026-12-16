-- Wounds: the drawing (love). One per body: the mesh without what came off, the stump caps, the flesh strands of a part
-- that still hangs, and a pass after the renderer's shading that paints the holes into its game-pixel picture. The meshes
-- are made only when something comes off; a new hole is just new numbers for the shader.
local C, U = ...
local ffi = require("ffi")
local lg = love.graphics
local G = {}
local FORMAT = {{"VertexPosition", "float", 3}, {"VertexNormal", "float", 3}, {"VertexTexCoord", "float", 2},
	{"BoneIndex", "float", 4}, {"BoneWeight", "float", 4}, {"PartId", "float", 1}}

local mark = lg.newShader([[
#pragma language glsl3
varying vec3 vRest; varying float vPart;
#ifdef VERTEX
attribute vec3 VertexNormal; attribute vec4 BoneIndex; attribute vec4 BoneWeight; attribute float PartId;
uniform mat4 bones[24];
uniform float middle;
vec4 position(mat4 transform_projection, vec4 v) {
	mat4 skin = bones[int(BoneIndex.x)] * BoneWeight.x + bones[int(BoneIndex.y)] * BoneWeight.y
	          + bones[int(BoneIndex.z)] * BoneWeight.z + bones[int(BoneIndex.w)] * BoneWeight.w;
	vec3 p = (skin * vec4(v.xyz, 1.0)).xyz;
	p.xy = -p.xy;
	vRest = v.xyz; vPart = PartId;
	vec4 clip = transform_projection * vec4((p.x + middle) * 4.0, (middle - p.y) * 4.0, 0.0, 1.0);
	clip.z = (-p.z / 128.0 - 0.0008) * clip.w;        // a hair nearer than the skin it lies on
	return clip;
}
#endif
#ifdef PIXEL
uniform vec4 holeP[32];      // at rest: centre, radius
uniform vec4 holeA[32];      // the way the bullet went, code (1 in, 2 out) + 4 * region
uniform float regionOf[24];
uniform int holes;
float hash(vec3 p) { return fract(sin(dot(p, vec3(12.9898, 78.233, 37.719))) * 43758.5453); }
void effect() {
	float n = hash(floor(vRest * 1.6));
	int best = 0;
	if (vPart > 99.5) {
		best = vPart > 102.5 ? 0 : (vPart > 101.5 ? 2 : (vPart > 100.62 ? 4 : (n > 0.5 ? 3 : 2)));
	} else {
		int region = int(regionOf[int(vPart + 0.5)] + 0.5);
		for (int i = 0; i < holes; i++) {
			int packed_ = int(holeA[i].w + 0.5);
			if (packed_ / 4 != region) continue;
			int kind = packed_ - region * 4;
			float r = holeP[i].w;
			vec3 rel = vRest - holeP[i].xyz;
			float along = dot(rel, holeA[i].xyz);
			if (abs(along) >= max(2.2, r * 1.2)) continue;
			vec3 p = rel - holeA[i].xyz * along;
			float d = length(p);
			float torn = d + (n - 0.5) * min(1.4, r * 0.45);
			bool exit_ = kind == 2;
			int code = 0;
			if (exit_ && r > 2.0 && torn < r * 0.55 && n > 0.86) code = 4;
			else if (torn < r) code = 3;
			else if (torn < r + (exit_ ? r * 0.3 : 0.2)) code = 2;
			else if (length(vec3(p.x, p.y, p.z < 0.0 ? p.z * 0.5 : p.z * 1.5)) < r * (exit_ ? 1.6 : 1.2) + 0.25) code = 1;
			best = max(best, code);
		}
	}
	love_Canvases[0] = vec4(float(best) / 4.0, 0.0, 0.0, 1.0);
}
#endif
]])

local function v3(c) return string.format("vec3(%.4f, %.4f, %.4f)", c[1] / 255, c[2] / 255, c[3] / 255) end
local K = C.COLOURS
local mix = lg.newShader([[
#pragma language glsl3
uniform Image marks; uniform Image info;
vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
	ivec2 p = ivec2(love_PixelCoord.xy);
	vec4 c = texelFetch(tex, p, 0);
	if (texelFetch(info, p, 0).g < 0.5) return c;
	int n[5] = int[5](0, 0, 0, 0, 0);
	for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) {
		vec4 m = texelFetch(marks, p * 4 + ivec2(x, y), 0);
		if (m.a > 0.5) n[int(m.r * 4.0 + 0.5)]++;
	}
	if (n[3] >= 3) return vec4(]] .. v3(K.hole) .. [[, 1.0);
	if (n[4] >= 3) return vec4(]] .. v3(K.bone) .. [[, 1.0);
	if (n[2] + n[3] >= 4) return vec4(]] .. v3(K.flesh) .. [[, 1.0);
	if (n[1] + n[2] + n[3] + n[4] >= 6) {
		float l = dot(c.rgb, vec3(0.3, 0.59, 0.11));
		return vec4(l < 0.16 ? ]] .. v3(K.soak[1]) .. [[ : (l < 0.38 ? ]] .. v3(K.soak[2]) .. [[ : ]] .. v3(K.soak[3]) .. [[), 1.0);
	}
	return c;
}
]])

local canvases = {}
local function marksFor(size)
	local c = canvases[size]
	if not c then
		c = lg.newCanvas(size * 4, size * 4, {format = "rgba8", dpiscale = 1, msaa = 0})
		c:setFilter("nearest", "nearest")
		canvases[size] = c
	end
	return c
end
local function data(floats)          -- a Lua list of floats as vertex data
	local d = love.data.newByteData(#floats * 4)
	local f = ffi.cast("float*", d:getFFIPointer())
	for i = 1, #floats do f[i - 1] = floats[i] end
	return d
end
local function indices(M, list)      -- vertex map of a list of triangles
	local d = love.data.newByteData(#list * 12)
	local f = ffi.cast("uint32_t*", d:getFFIPointer())
	for i, t in ipairs(list) do
		for k = 0, 2 do f[(i - 1) * 3 + k] = M.idx and M.idx[t * 3 + k] or t * 3 + k end
	end
	return d
end
local function compact(M, list, D)   -- a small mesh of its own with those triangles
	local d = love.data.newByteData(#list * 3 * 68)
	local f = ffi.cast("uint8_t*", d:getFFIPointer())
	local src = ffi.cast("const uint8_t*", M.v)
	for i, t in ipairs(list) do
		for k = 0, 2 do ffi.copy(f + ((i - 1) * 3 + k) * 68, src + C.vert(M, t, k) * 4, 68) end
	end
	if D then C.rebind(D, ffi.cast("float*", d:getFFIPointer()), #list * 3) end
	local m = lg.newMesh(FORMAT, #list * 3, "triangles", "static")
	m:setVertices(d)
	return m
end
local function capMesh(floats)
	if not floats[1] then return nil end
	local m = lg.newMesh(FORMAT, #floats / 17, "triangles", "static")
	m:setVertices(data(floats))
	return m
end
local function full(M, list, D)      -- every vertex of the model, drawing only the listed triangles
	local d = love.data.newByteData(M.nv * 68)
	ffi.copy(d:getFFIPointer(), M.v, M.nv * 68)
	if D then C.rebind(D, ffi.cast("float*", d:getFFIPointer()), M.nv) end
	local m = lg.newMesh(FORMAT, M.nv, "triangles", "static")
	m:setVertices(d)
	m:setVertexMap(indices(M, list), "uint32")
	return m
end

-- the draw object of one body or piece. M = core model; get() returns {holes, gone, caps, only, strands, version, shape}
function G.object(M, get)
	local o = {}
	local built, shape, bodyMesh, caps, strands, room, whole, holeP, holeA, count, regionOf, drawn
	local function release(m) if m then m:release() end end
	local function build()
		local s = get()
		if shape ~= s.shape then
			release(bodyMesh) release(caps)
			bodyMesh, caps = nil, nil
			if s.only then
				if #s.only * 3 > M.nv then bodyMesh = full(M, s.only) else bodyMesh = compact(M, s.only) end
			elseif next(s.gone) or (s.D and s.D.breaks[1]) then
				local kept = {}
				for t = 0, M.nt - 1 do if not s.gone[t] then kept[#kept + 1] = t end end
				bodyMesh = full(M, kept, s.D)
			end
			caps = capMesh(s.caps)
			shape, built = s.shape, nil
		end
		if built ~= s.version then
			holeP, holeA, count = {}, {}, #s.holes
			for i = 1, C.MAXHOLES do
				local h = s.holes[i]
				holeP[i] = h and {h.x, h.y, h.z, h.r} or {0, 0, 0, 0}
				holeA[i] = h and {h.ax, h.ay, h.az, h.code + 4 * h.region} or {0, 0, 1, 0}
			end
			regionOf = regionOf or {}
			for i = 1, 24 do regionOf[i] = M.region[i] or 1 end
			built = s.version
		end
		-- the strands move: their few vertices are written again for every picture
		drawn = s.strands and #s.strands / 17 or 0
		if drawn > 0 then
			if not strands or room < drawn then
				release(strands)
				room = math.max(96, drawn)
				strands = lg.newMesh(FORMAT, room, "triangles", "stream")
			end
			strands:setVertices(data(s.strands))
			strands:setDrawRange(1, drawn)
		end
	end
	-- in the renderer's geometry pass, in place of lg.draw(model.mesh)
	function o.geometry(shader, model)
		build()
		whole = bodyMesh or model.mesh
		lg.draw(whole)
		if caps then lg.draw(caps) end
		if drawn > 0 then lg.draw(strands) end
	end
	-- after the renderer's shading pass: B = its buffers, bones = the matrices it drew with
	function o.paint(B, size, bones)
		if not (count > 0 or caps or drawn > 0) then return end
		local marks = marksFor(size)
		lg.setCanvas({marks, depthstencil = B.depth})
		lg.clear({0, 0, 0, 0}, false, false)
		lg.setBlendMode("replace", "premultiplied")
		lg.setDepthMode("lequal", false)
		lg.setShader(mark)
		mark:send("bones", "row", unpack(bones))
		if mark:hasUniform("middle") then mark:send("middle", size / 2) end
		if mark:hasUniform("holes") then mark:send("holes", count) end
		if mark:hasUniform("holeP") then mark:send("holeP", unpack(holeP)) end
		if mark:hasUniform("holeA") then mark:send("holeA", unpack(holeA)) end
		if mark:hasUniform("regionOf") then mark:send("regionOf", unpack(regionOf)) end
		if count > 0 then lg.draw(whole) end            -- the shader leaves alone what no hole is near
		if caps then lg.draw(caps) end
		if drawn > 0 then lg.draw(strands) end
		lg.setDepthMode()
		lg.setCanvas(B.work) lg.clear(0, 0, 0, 0)
		lg.setShader(mix)
		mix:send("marks", marks)
		mix:send("info", B.info)
		lg.draw(B.col)
		lg.setCanvas(B.col) lg.clear(0, 0, 0, 0)
		lg.setShader()
		lg.draw(B.work)
	end
	function o.release() release(bodyMesh) release(caps) release(strands) built, shape, bodyMesh, caps, strands, whole = nil, nil, nil, nil, nil, nil end
	return o
end

return G
