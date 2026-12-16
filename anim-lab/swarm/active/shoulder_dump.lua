-- args: mod files, code folder, this folder, out file, "base"|"now": bone matrices of many falls, every 0.1 s
local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = arg[5] == "base" and assert(loadstring(assert(io.open(arg[3] .. "/base/ragdoll.lua", "rb")):read("*a"), "base"))() or C.R
local f = assert(io.open(arg[4], "w"))
for _, from in ipairs({"front", "behind", "left", "right"}) do
	for s = 1, 12 do
		for _, o in ipairs({{}, {knife = true}, {unconscious = true}, {weapon = "remington_870"}}) do
			if s <= 4 or not next(o) then
				local q = {from = from, seed = 100 + s, module = R} for k, v in pairs(o) do q[k] = v end
				local rag, hit = C.body(q) hit()
				local k = 0
				repeat
					R.update(rag, 1 / 60) k = k + 1
					if k % 6 == 0 or rag.done then
						local line = {}
						for _, m in ipairs(R.matrices(rag)) do for i = 1, 16 do line[#line + 1] = string.format("%.4f", m[i]) end end
						f:write(rag.done and "1 " or "0 ", table.concat(line, " "), "\n")
					end
				until rag.done or k > 360
				R.remove(rag)
			end
		end
	end
end
f:close()
