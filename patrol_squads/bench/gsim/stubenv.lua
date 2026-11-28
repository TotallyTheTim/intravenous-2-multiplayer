-- Auto-stub environment for loading the game's bytecode outside the engine. Any unknown global becomes a stub: indexing
-- or calling it gives another stub, so module top-level code runs; only what we actually exercise needs to be real.
STUBBED = {}
local stubmt = {}
local function stub(name) return setmetatable({ __stubname = name }, stubmt) end
stubmt.__index = function(t, k) local s = stub(rawget(t, "__stubname") .. "." .. tostring(k)) rawset(t, k, s) return s end
stubmt.__call = function(t, ...) return stub(rawget(t, "__stubname") .. "()") end
for _, op in ipairs({ "__add", "__sub", "__mul", "__div", "__mod", "__pow", "__unm", "__concat" }) do
  stubmt[op] = function(a, b) return 0 end
end
stubmt.__lt = function() return false end
stubmt.__le = function() return false end
STUB = stub
IS_STUB = function(v) return type(v) == "table" and getmetatable(v) == stubmt end
setmetatable(_G, { __index = function(t, k)
  if type(k) ~= "string" then return nil end
  local s = stub(k) rawset(t, k, s) STUBBED[#STUBBED + 1] = k return s end })
-- classes register themselves: keep them by class name
REG = {}
local _require = require
loaded = {}
require = function(name)
  if loaded[name] ~= nil then return loaded[name] end
  local key = "CH_" .. name:gsub("[/%.]", "_")
  local ch = rawget(_G, key)
  if ch then
    local f, e = loadstring(ch, "=" .. name) if not f then error(e) end
    loaded[name] = true
    local r = f() loaded[name] = r == nil and true or r return loaded[name]
  end
  if name == "ffi" or name == "bit" then return _require(name) end
  loaded[name] = stub("require:" .. name) return loaded[name]
end
