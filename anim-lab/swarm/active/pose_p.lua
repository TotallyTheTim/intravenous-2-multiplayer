local C = assert(loadfile(arg[3] .. "/common.lua"))()
local rag = C.body({seed = 1})
for _, n in ipairs({"pelvis","chest","neck","head","hipL","hipR","knL","knR","anL","anR","shL","shR"}) do local p = rag.p[n] print(n, string.format("%.1f %.1f %.1f", p[1], p[2], p[3])) end
