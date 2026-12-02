-- Hot reload for test builds (COOP.DEBUG): re-runs co-op, PVP and akimbo inside a running game, no restart.
-- Every module run is tracked: the game fields it replaced (functions and tables; a diff of the reachable game tables
-- before/after), the event receivers it added, the frameFns it appended and the UI classes it registered. A reload
-- first undoes all of that (newest change first, so stacked wrappers unwind in order), then runs the fresh files from
-- disk in load order again. Module state carries over: the top-level locals and module-table fields that hold data
-- (see carries) get their old values back as each fresh file returns.
-- Other mods load through hot.mod (their main.lua; game._coopHot is this table). co-op loads first (local mods load
-- alphabetically), so it can track them.
-- Trigger: iv2-harness/hot.py -> agent cmd `COOP.hot.reload()`. Result: <save dir>\coop_hot_<pid>.txt.
-- Not covered (see MODLOG "Hot reload"): wrappers put on single objects (per NPC, per menu) and entries deeper
-- than the scan keep the old code until rebuilt, and FIXED modules and every mod's main.lua need a restart.

local G = COOP.native and COOP.native.G

local hot = {
	gen = 0,
	order = {},   -- record keys (chunk names, plus "wire": main.lua's post-load wiring) in load order
	records = {}, -- key -> { ctx, name, patches = {{t, k, old, new, seq}}, receivers, frames, guis, postLoad, locals }
	-- Restart only: ffi Steam callbacks (re-running frees them under Steam = native crash), the enet host,
	-- love.quit/frame hooks and the agent poll (its seq would reset and re-run the reload). main.lua loads this
	-- file outside the tracked list.
	FIXED = { ["coop/log"] = true, ["coop/net/steam"] = true, ["coop/net/transport"] = true, ["coop/agent"] = true },
	dir = G and G.MOD_DIRECTORY, -- only set while the game loads mods
	env = G and G.getfenv(1),
	prefix = "mods/coop/",
	envs = {}, -- every tracked mod's env: scan roots
}
COOP.hot = hot

local enabled = COOP.DEBUG and G ~= nil and hot.dir ~= nil and G.os.getenv("IV2_COOP_NOHOT") ~= "1" -- NOHOT=1: bisect switch

do
	local src = G and G.debug and G.debug.getinfo(1, "S").source

	hot.prefix = src and src:match("^(.-)coop/hot%.lua$") or hot.prefix
end

local coopCtx = { env = hot.env, dir = hot.dir, prefix = hot.prefix, require = require }
local ctxs = { coopCtx }

hot.envs[1] = hot.env
game._coopHot = hot -- before the first scan: not a module's patch

local known = setmetatable({}, { __mode = "k" }) -- table -> { key -> function or table } as last seen

-- Tables a mod can patch: the mods' envs, the game globals, love.*, every game module, down to the registries'
-- entries (weapons.registeredByID.base_weapon is 4 deep). Only string keys are followed: arrays hold copies of
-- registry entries or bulk data (animations, level objects).
local DEPTH = 4

-- Breadth first: every table at its shortest depth. Depth first, a table first reached by a longer path wasn't
-- descended (objects.registeredByID via some 4-deep alias: the camera class never scanned), so a wrap in it was
-- never recorded, a reload wrapped it again over the stale one (cam_light: joiner camera never broke).
local function eachTable(fn)
	local seen = { [COOP] = true, [hot] = true }
	local level = { G, G.love, G.package and G.package.loaded }

	for _, e in ipairs(hot.envs) do
		level[#level + 1] = e
	end

	for d = 1, DEPTH do
		local nextLevel = {}

		for _, t in ipairs(level) do
			if type(t) == "table" and not seen[t] then
				seen[t] = true
				fn(t)

				if d < DEPTH then
					for k, v in next, t do
						if type(v) == "table" and type(k) == "string" and not seen[v] then
							nextLevel[#nextLevel + 1] = v
						end
					end
				end
			end
		end

		level = nextLevel
	end
end

-- Functions and tables under string keys (methods, registries: weapons.registeredByID.x), functions under object
-- keys. Not array entries: engine lists are live (gui.allCreatedElements: an element knows its place there, undoing
-- one made kill() miss and removeAllUIElements loop forever), so a file that appends to a game list removes its old
-- entry itself (menu.lua, menu_mp.lua, dualwield.lua). Not tables keyed by an object: caches beside untracked ones
-- (cache.textureDimensions[image] next to the image cache: undoing one desynced them).
local function tracked(v, k)
	local tv, tk = type(v), type(k)

	if tk == "number" then
		return false
	end

	return tv == "function" or tv == "table" and tk == "string"
end

local function snapshot(t)
	local s = {}

	for k, v in next, t do
		if tracked(v, k) then
			s[k] = v
		end
	end

	return s
end

local function record(patches, t, k, old, new)
	hot.seq = (hot.seq or 0) + 1
	patches[#patches + 1] = { t, k, old, new, hot.seq }
end

-- Changed function/table fields since the last scan. Tables first seen now (a game module loaded meanwhile) aren't
-- patches: undoing them would wipe game code.
local function scan(patches)
	eachTable(function(t)
		local old = known[t]

		if not old then
			known[t] = snapshot(t)

			return
		end

		local changes

		for k, v in next, t do
			if old[k] ~= v and (old[k] ~= nil or tracked(v, k)) then
				changes = changes or {}
				changes[#changes + 1] = { k, old[k], v }
			end
		end

		for k, v in next, old do
			if rawget(t, k) == nil then
				changes = changes or {}
				changes[#changes + 1] = { k, v, nil }
			end
		end

		if changes then
			for _, c in ipairs(changes) do
				record(patches, t, c[1], c[2], c[3])
				old[c[1]] = tracked(c[3], c[1]) and c[3] or nil
			end
		end
	end)
end

-- State that survives a reload: data, not code or constants. A table only when it started empty or nil (a state
-- container: `local lines = {}`, `roster = {}`, `pvp.match` made at runtime) and holds no functions (hook lists,
-- classes, modules); a filled one is a constant table the edit may have changed. ALL_CAPS names are constants.
local function hasFns(t, depth)
	for _, v in next, t do
		if type(v) == "function" or depth > 1 and type(v) == "table" and hasFns(v, depth - 1) then
			return true
		end
	end

	return false
end

local function carries(name, old, new, startedEmpty)
	if old == nil or old == new or type(old) == "function" or type(new) == "function" then
		return false
	end

	-- ALL_CAPS: constants. A leading _: the engine's own fields (events sets obj._REH = true on removal; carried onto
	-- the fresh module table, events.send stopped advancing past its receiver and the later ones never ran).
	if type(name) == "string" and (name:match("^[A-Z][A-Z0-9_]*$") or name:sub(1, 1) == "_") then
		return false
	end

	if new ~= nil and type(old) ~= type(new) then
		return false
	end

	if type(old) == "table" then -- nil at load (made at runtime: pvp.match) or {} at load
		-- Nil at load: runtime state, all of it or none (the fresh file has nothing to replace it with). Partly
		-- carried, caches broke: players.primaryActor (an actor: fields hold functions) dropped -> PLAYER_REMOVED
		-- removed the game's primary twice; sw.boxWorld kept but sw.boxMiss ({}) and sw.doors (door list) dropped ->
		-- the "same world" guard never rebuilt them.
		if new == nil then
			return true
		end

		return startedEmpty == true and next(old) ~= nil and not hasFns(old, 2)
	end

	return true
end

-- The closures a module's top-level locals hold: its local functions and its module tables' functions. Their
-- upvalues are the file's locals.
local function closuresOf(locals)
	local fns = {}

	for _, e in pairs(locals) do
		if type(e.v) == "function" then
			fns[#fns + 1] = e.v
		elseif e.fieldsEmpty then
			for _, fv in next, e.v do
				if type(fv) == "function" then
					fns[#fns + 1] = fv
				end
			end
		end
	end

	return fns
end

-- A carried table's entries go into the fresh (empty) one: whatever took the fresh table during load (an alias
-- `local pending = snapshot.pending`, another module) sees the state too. Swapping in the old table split them.
local function carryInto(fresh, old)
	if type(fresh) ~= "table" or type(old) ~= "table" then
		return false
	end

	for k, v in next, old do
		rawset(fresh, k, v)
	end

	return true
end

-- A chunk's top-level locals as it returns (a "return" hook; level 2 = the returning chunk). With carry (the previous
-- run's state), data locals and the data fields of module tables get their old values back.
local function onReturn(rec, carry)
	return function()
		local info = G.debug.getinfo(2, "S")

		if not info or info.what ~= "main" or info.source ~= rec.key then
			return
		end

		local locals, sets = {}, {}
		local i = 1

		while true do
			local name, v = G.debug.getlocal(2, i)

			if not name then
				break
			end

			if name:sub(1, 1) ~= "(" then
				-- Emptiness as the fresh file made it (a carried table isn't empty any more, still state).
				local entry = { v = v, empty = type(v) == "table" and next(v) == nil }

				if type(v) == "table" and hasFns(v, 1) then
					entry.fieldsEmpty = {}

					for k, fv in next, v do
						if type(fv) == "table" and next(fv) == nil then
							entry.fieldsEmpty[k] = true
						end
					end
				end

				local old = carry and carry.values[name]

				if carry and carries(name, old, v, entry.empty) then
					if not carryInto(v, old) then
						sets[name] = { old } -- set through the closures below: LuaJIT has closed the upvalues by now
					end

					carry.n = carry.n + 1
					carry.names[#carry.names + 1] = name
				elseif carry and type(v) == "table" and type(old) == "table" and old ~= v and hasFns(v, 1)
					and not hot.merged[v] then
					hot.merged[v] = true -- once: another file's alias of this module (sync_throw's `session`) isn't its owner
					-- A module table: the fresh one stays (other files hold it), its data fields come back.
					local empty = entry.fieldsEmpty

					for k, ov in next, old do
						if carries(k, ov, rawget(v, k), empty[k]) then
							if not carryInto(rawget(v, k), ov) then
								rawset(v, k, ov)
							end

							carry.n = carry.n + 1
							carry.names[#carry.names + 1] = name .. "." .. tostring(k)
						end
					end
				end

				locals[name] = entry
			end

			i = i + 1
		end

		for _, f in ipairs(closuresOf(locals)) do
			local j = 1

			while true do
				local name = G.debug.getupvalue(f, j)

				if not name then
					break
				end

				if sets[name] then
					G.debug.setupvalue(f, j, sets[name][1])
				end

				j = j + 1
			end
		end

		for name, set in pairs(sets) do
			locals[name].v = set[1]
		end

		rec.locals = locals
	end
end

-- The previous run's state as it is now: a scalar local lives on in the closures' upvalues, not in the value seen
-- at load.
local function stateOf(rec)
	local carry = { values = {}, n = 0, names = {} }
	local now = {}

	local function visitFn(f)
		local i = 1

		while true do
			local name, v = G.debug.getupvalue(f, i)

			if not name then
				break
			end

			if now[name] == nil and rec.locals[name] then
				now[name] = { v }
			end

			i = i + 1
		end
	end

	for _, f in ipairs(closuresOf(rec.locals or {})) do
		visitFn(f)
	end

	for name, e in pairs(rec.locals or {}) do
		carry.values[name] = now[name] and now[name][1] or e.v
	end

	return carry
end

-- Boot runs consecutive modules with nothing else in between: one scan covers a stretch of them (pending holds the
-- stretch's first record, which gets the stretch's changes). Restart-only modules get their own scans (a reload must
-- not undo them), and every place other code runs next flushes first: main.lua after its wiring, hot.mod, the
-- POST_MODS_LOADED handlers, a reload. 2 scans per module made the boot ~5 s slower.
local function flush()
	if hot.pending then
		scan(hot.pending.patches)
		hot.pending = nil
	end
end

hot.flush = flush

local function baseline()
	if hot.pending then
		flush()
	else
		scan({}) -- whatever changed since the last scan (the game, other mods) isn't this module's
	end
end

local function fixed(rec)
	return rec.ctx == coopCtx and hot.FIXED[rec.name]
end

if enabled then
	scan({})

	-- Record the receivers each module adds. Installed before the first module, never undone.
	local addFunctionReceiver = events.addFunctionReceiver

	events.addFunctionReceiver = function(self, obj, func, ev, ...)
		local rec = hot.current

		if rec then
			-- POST_MODS_LOADED handlers re-wrap game functions after every mod is in (sync_players keeps its action
			-- wrappers outermost that way): what they patch belongs to their module, and a reload fires them again.
			if ev == game.EVENTS.POST_MODS_LOADED then
				local inner = func

				func = function(...)
					local prev = hot.current

					if not hot.batch then
						baseline() -- other mods loaded since (Workshop mods come after local ones): not this module's
					end

					hot.current = rec

					local ok, err = pcall(inner, ...)

					hot.current = prev

					if not hot.batch then
						scan(rec.patches)
					end

					if not ok then
						error(err, 0)
					end
				end
				rec.postLoad = rec.postLoad or {}
				rec.postLoad[#rec.postLoad + 1] = func
			end

			rec.receivers[#rec.receivers + 1] = { obj, ev }
		end

		return addFunctionReceiver(self, obj, func, ev, ...)
	end

	-- gui.register refuses a name it already has (engine/gui.lua): undo forgets the module's UI classes.
	local register = gui.register

	gui.register = function(name, ...)
		local rec = hot.current

		if rec then
			rec.guis = rec.guis or {}
			rec.guis[#rec.guis + 1] = name
		end

		return register(name, ...)
	end

	scan({}) -- the two wrappers above are the baseline, not a module's patches
end

-- Runs one module (a function) and records what it changed. rec: { key, ctx, name } for a file, nil for "wire".
function hot.run(key, fn, rec, carry)
	if not hot.records[key] then
		hot.order[#hot.order + 1] = key
	end

	if not enabled then
		hot.records[key] = rec or {}

		return fn()
	end

	rec = rec or { key = key }
	rec.patches, rec.receivers, rec.frames = {}, {}, {}

	local nFrames = #COOP.frameFns

	hot.records[key] = rec

	local own = fixed(rec)

	if not hot.batch and (own or not hot.pending) then
		baseline()
	end

	hot.current = rec

	local hook, mask, count = G.debug.gethook()

	if rec.ctx then
		G.debug.sethook(onReturn(rec, carry), "r")
	end

	local ok, err = G.xpcall(fn, G.debug.traceback)

	if rec.ctx then
		if hook then
			G.debug.sethook(hook, mask, count)
		else
			G.debug.sethook()
		end
	end

	hot.current = nil

	for i = nFrames + 1, #COOP.frameFns do
		rec.frames[#rec.frames + 1] = COOP.frameFns[i]
	end

	if not hot.batch then -- a reload scans once at its end
		if own then
			scan(rec.patches)
		else
			hot.pending = hot.pending or rec
		end
	end

	if not ok then
		error(err, 0)
	end

	return err
end

local function track(ctx, name, chunk, carry)
	local key = ctx.prefix .. name .. ".lua"

	return hot.run(key, chunk or function()
		return ctx.require(name)
	end, { key = key, ctx = ctx, name = name }, carry)
end

function hot.require(name)
	return track(coopCtx, name)
end

-- Another mod's main.lua: hot.mod({ "pvp" }) loads (and tracks) those files of the calling mod, with its env and
-- folder. Its main.lua itself isn't re-run by a reload.
function hot.mod(names)
	local info = G.debug.getinfo(2, "S")
	local env = G.getfenv(2)
	local ctx = { env = env, dir = G.MOD_DIRECTORY, prefix = info.source:match("^(.-)main%.lua$") or "", require = env.require }

	hot.envs[#hot.envs + 1] = env
	ctxs[#ctxs + 1] = ctx

	for _, name in ipairs(names) do
		track(ctx, name)
	end

	flush() -- the rest of that main.lua and the mods after it aren't tracked
end

local NIL, GONE = {}, {}

-- Every patch of the given modules, newest first. Time order, not module order: a POST_MODS_LOADED re-wrap
-- belongs to an early module (sync_players) but sits on top of later modules' wrappers (spectate).
local function newestFirst(keys)
	local all = {}

	for _, key in ipairs(keys) do
		for _, p in ipairs(hot.records[key].patches) do
			all[#all + 1] = p
		end
	end

	table.sort(all, function(a, b)
		return a[5] > b[5]
	end)

	return all
end

-- Does f call target through its upvalues (a wrapper of it, or a wrapper of a wrapper)?
local function wraps(f, target, depth)
	local i = 1

	while true do
		local name, v = G.debug.getupvalue(f, i)

		if not name then
			return false
		end

		if v == target or depth > 1 and type(v) == "function" and wraps(v, target, depth - 1) then
			return true
		end

		i = i + 1
	end
end

-- Walks the undo order on a shadow copy. A field that no longer holds what a patch put there: something wrapped it
-- again on top (another mod wrapping co-op's wrapper: undoing would drop that layer, keeping it would stack co-op's
-- twice, so refuse), or the game replaced it since (nothing of ours left there: skip that field).
local function layered(patches)
	local shadow, keys = {}, {}

	for _, p in ipairs(patches) do
		local t, k, old, new = p[1], p[2], p[3], p[4]
		local s = shadow[t] or {}

		shadow[t] = s

		local cur = s[k]

		if cur == GONE then
			p.skip = true
		else
			if cur == nil then
				cur = rawget(t, k)
			elseif cur == NIL then
				cur = nil
			end

			if cur ~= new then
				if type(cur) == "function" and type(new) == "function" and wraps(cur, new, 3) then
					keys[#keys + 1] = tostring(k)
				else
					p.skip = true
					s[k] = GONE
				end
			else
				s[k] = old == nil and NIL or old
			end
		end
	end

	return keys
end

local function undo(rec, dropFrames)
	for _, r in ipairs(rec.receivers) do
		pcall(events.removeFunctionReceiver, events, r[1], r[2])
		-- removeFunctionReceiver marks the object "removed while dispatching" (_REH): events.send would stop
		-- advancing past its other receivers. Not dispatching now.
		pcall(rawset, r[1], "_REH", false)
	end

	for _, fn in ipairs(rec.frames) do
		dropFrames[fn] = true
	end

	for _, name in ipairs(rec.guis or {}) do
		gui.elements[name] = nil
	end
end

function hot.counts()
	local receivers, patches = 0, 0

	for _, list in pairs(events.functionReceivers or {}) do
		receivers = receivers + #list
	end

	for _, rec in pairs(hot.records) do
		patches = patches + #(rec.patches or {})
	end

	return { frameFns = #COOP.frameFns, receivers = receivers, patches = patches }
end

local function ack(fields)
	local c = hot.counts()
	local line = string.format("gen=%d ok=%s frameFns=%d receivers=%d patches=%d %s\n", hot.gen, tostring(fields.ok),
		c.frameFns, c.receivers, c.patches, fields.msg or "")

	pcall(G.love.filesystem.write, "coop_hot_" .. tostring(COOP.agent and COOP.agent.pid or "x") .. ".txt", line)
	COOP.log.info("hot: " .. line)

	return fields.ok, fields.msg
end

local function loading()
	local co = G.loadingScreen and G.loadingScreen.loadingCoroutine

	return co ~= nil and coroutine.status(co) ~= "dead"
end

-- A function from one of the tracked files (or a file they required: pvp's gamemodes/), not from a FIXED module, a
-- main.lua or an agent command.
local function ours(src)
	for _, ctx in ipairs(ctxs) do
		if src:sub(1, #ctx.prefix) == ctx.prefix and not src:find("/agent/", 1, true) then
			local name = src:sub(#ctx.prefix + 1):gsub("%.lua$", "")

			-- main.lua (every mod's) and hot.lua are never re-run: what they put in stays.
			return not (name == "main" or ctx == coopCtx and (hot.FIXED[name] or name == "coop/hot"))
		end
	end

	return false
end

-- fresh: rebuild every module's state from scratch instead of carrying it over.
function hot.reload(fresh)
	hot.gen = hot.gen + 1

	if not enabled then
		return ack({ ok = false, msg = "disabled (release build or no mod dir)" })
	end

	if loading() then
		return ack({ ok = false, msg = "refused: a level is loading" })
	end

	flush()

	local keys = {}

	for _, key in ipairs(hot.order) do
		if not fixed(hot.records[key]) then
			keys[#keys + 1] = key
		end
	end

	-- Wraps our code put in after loading (pvp.hookMoney at a match start, on top of gear.lua's): undone with the
	-- modules, newest first, so nothing of the old code stays wrapped in; that code hooks again once it runs (its
	-- guards compare against the fresh mod table). Not the restart-only modules' or agent commands'.
	local runtime = {}

	scan(runtime)

	for _, p in ipairs(runtime) do
		local src = type(p[4]) == "function" and G.debug.getinfo(p[4], "S").source

		if src and ours(src) then
			local last = hot.records[keys[#keys]].patches

			last[#last + 1] = p
		end
	end

	-- Compile everything before touching anything: a syntax error leaves the running mods as they were.
	local chunks = {}

	for _, key in ipairs(keys) do
		local rec = hot.records[key]

		if rec.ctx then
			local f = G.io.open(rec.ctx.dir .. "/" .. rec.name .. ".lua", "r")

			if not f then
				return ack({ ok = false, msg = "missing " .. key })
			end

			local src = f:read("*all")

			f:close()

			local chunk, err = G.loadstring(src, key)

			if not chunk then
				return ack({ ok = false, msg = "compile: " .. tostring(err) })
			end

			G.setfenv(chunk, rec.ctx.env)
			chunks[key] = chunk
		end
	end

	local t0 = G.love.timer.getTime()
	local patches = newestFirst(keys)
	local conflicts = layered(patches)

	if #conflicts > 0 then
		return ack({ ok = false, msg = "refused: wrapped again by another mod: " .. table.concat(conflicts, ",") .. " (restart)" })
	end

	local carry = {}

	for _, key in ipairs(keys) do
		carry[key] = not fresh and hot.records[key].ctx and stateOf(hot.records[key]) or nil
	end

	local drop, skipped = {}, 0

	for _, key in ipairs(keys) do
		undo(hot.records[key], drop)
	end

	for _, p in ipairs(patches) do
		if p.skip then
			skipped = skipped + 1
		else
			rawset(p[1], p[2], p[3])

			if known[p[1]] then
				known[p[1]][p[2]] = tracked(p[3], p[2]) and p[3] or nil
			end
		end
	end

	-- A new list: this runs inside log.lua's ipairs over the old one, which must stay intact for this frame.
	local frames = {}

	for _, fn in ipairs(COOP.frameFns) do
		if not drop[fn] then
			frames[#frames + 1] = fn
		end
	end

	COOP.frameFns = frames

	local carried, wired = 0, false

	hot.carried, hot.merged = {}, {}

	-- Nothing else runs between the modules from here on: one scan before and one after them all (~0.1 s each) instead
	-- of two per module. The net change is all a later undo needs; it goes on the last record (see endBatch).
	scan({})
	hot.batch = true

	local function endBatch(key)
		hot.batch = nil
		scan(hot.records[key].patches)
	end

	for _, key in ipairs(keys) do
		local old = hot.records[key]
		local ok, err

		if old.ctx then
			-- As while the game loads a mod (extrafilesystem loadLocalMod): its relative paths (textures, data files)
			-- resolve in its folder only then.
			local fs = G.love.filesystem

			G.MOD_DIRECTORY = old.ctx.dir
			pcall(fs.setCurrentDirectory, old.ctx.dir)
			ok, err = pcall(track, old.ctx, old.name, chunks[key], carry[key])
			pcall(fs.clearCurrentDirectory, old.ctx.dir)
			G.MOD_DIRECTORY = nil
			carried = carried + (carry[key] and carry[key].n or 0)

			for _, name in ipairs(carry[key] and carry[key].names or {}) do
				hot.carried[#hot.carried + 1] = old.name .. ":" .. name -- what came back, for a look when state misbehaves
			end
		else
			ok, err = pcall(hot.run, key, COOP.wire)
		end

		if not ok then
			endBatch(key)

			-- It died before returning (no locals seen): the next reload takes this file's state from the old run's
			-- closures, which still hold it.
			local rec = hot.records[key]

			if rec ~= old and not rec.locals then
				rec.locals = old.locals
			end

			-- main.lua's wiring back (log, ticks, the agent poll) if it hadn't run yet: the game keeps going on the
			-- files run so far, and the fixed file reloads like any other edit.
			if not wired then
				pcall(hot.run, "wire", COOP.wire)
				flush()
			end

			return ack({ ok = false, msg = "run " .. key .. ": " .. tostring(err):gsub("\n", " | ")
				.. " (fix it and save: the next reload starts over; restart if the game misbehaves meanwhile)" })
		end

		wired = wired or key == "wire"
	end

	for _, key in ipairs(keys) do
		for _, fn in ipairs(hot.records[key].postLoad or {}) do
			local ok, err = pcall(fn)

			if not ok then
				endBatch(key)

				return ack({ ok = false, msg = "post-load " .. key .. ": " .. tostring(err):gsub("\n", " | ") })
			end
		end
	end

	endBatch(keys[#keys])

	if G.jit then
		G.jit.flush()
	end

	return ack({ ok = true, msg = string.format("modules=%d carried=%d skipped=%d ms=%.0f%s", #keys, carried, skipped,
		(G.love.timer.getTime() - t0) * 1000, fresh and " fresh" or "") })
end
