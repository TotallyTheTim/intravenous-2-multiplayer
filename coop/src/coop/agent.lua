-- Test bridge for automated runs (COOP.DEBUG only). Each instance polls files/agent/cmd_<pid>.lua through
-- the mod-local require (it re-reads the file every call) and runs `run` once per new `seq`:
--   return { seq = 3, run = function() COOP.net.session.host() end }
-- Results go to the overlay/window title via COOP.log, which an outside script can read per window.

local agent = {
	POLL = 0.25,
	timer = 0,
	lastSeq = nil,
}
COOP.agent = agent

local ffi = COOP.native and COOP.native.ffi

if ffi then
	pcall(ffi.cdef, "unsigned long GetCurrentProcessId(void);")

	local ok, pid = pcall(function()
		return tonumber(ffi.C.GetCurrentProcessId())
	end)

	agent.pid = ok and pid or nil
end

function agent.tick(dt)
	if not COOP.DEBUG or not agent.pid then
		return
	end

	agent.timer = agent.timer - dt

	if agent.timer > 0 then
		return
	end

	agent.timer = agent.POLL

	local ok, cmd = pcall(require, "agent/cmd_" .. agent.pid)

	if ok and type(cmd) == "table" and cmd.seq ~= agent.lastSeq then
		agent.lastSeq = cmd.seq

		if cmd.run then
			COOP.log.guard("agent cmd " .. tostring(cmd.seq), cmd.run)
		end
	end
end
