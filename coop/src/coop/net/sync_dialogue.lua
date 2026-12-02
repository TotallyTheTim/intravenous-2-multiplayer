-- Dialogue follows the host. Every answer pick, including the plain "continue" of a line and choices like
-- "kill him" / "spare him", in cutscenes and in radio chatter (mobile dialogue), goes through
-- onPickAnswer. The host's picks are sent as { question, answer }; the client can't pick anything itself
-- and applies the host's pick once its own copy of the dialogue reaches that question.
--   dlg (reliable, host -> client): { q = question ID, a = answer ID, m = mobile }

local sd = {
	queue = {}, -- client: host picks its dialogue hasn't reached yet
	history = {}, -- host: picks made in the running cutscene, replayed to a client that joins mid-way
	MAX_AGE = 60, -- seconds; a pick for a dialogue the client never shows is dropped
	WAIT_TEXT = "The host is choosing",
}
COOP.net.dialogue = sd

local G = COOP.native.G
local session = COOP.net.session
local replaying = false

local function online()
	return session.ready() and game.worldObject ~= nil
end

local function wrap(class, mobile)
	local orig = class.onPickAnswer

	class.onPickAnswer = function(self, answerID, ...)
		if online() and session.isClient() and not replaying then
			return -- the host decides
		end

		-- Recorded while hosting even before anyone joined: a level intro runs before the friend is in.
		if session.isHost() and self.questionData and not self.finished then
			local pick = { t = "dlg", q = self.questionData.id, a = answerID, m = mobile or nil }

			if online() then
				session.send(pick, true)
			end

			if not mobile and cutscene.state:getCutscene() then
				sd.history[#sd.history + 1] = pick
			end
		end

		return orig(self, answerID, ...)
	end

	return orig
end

-- A joiner's Steve has no debrief/inquiry ID of its own (the host starts the cutscene), so replaying the host's
-- "begin debrief" wrote a fact keyed nil: the pick crashed halfway and the joiner's dialogue stayed open
-- (hideout, 2026-10-08). A nil key is never a fact.
local origFactTable = game.setPlaythroughFactTable

game.setPlaythroughFactTable = function(fact, key, ...)
	if key ~= nil then
		return origFactTable(fact, key, ...)
	end
end

local origPick = wrap(G.dialogue, false)
local origMobilePick = wrap(G.dialogueMobile, true)

session.on("dlg", function(msg)
	if session.isClient() then
		sd.queue[#sd.queue + 1] = { q = msg.q, a = msg.a, m = msg.m, t = love.timer.getTime() }
	end
end)

local function current(mobile)
	local h = G.dialogueHandler
	local d = mobile and h.currentMobileDialogue or h.currentDialogue

	return d and not d.finished and d.questionData and d or nil
end

function sd.tick()
	if not session.isClient() then
		return
	end

	if COOP.banner == sd.WAIT_TEXT then
		COOP.banner = nil
	end

	local now = love.timer.getTime()

	-- Picks arrive in dialogue order. A matching pick further down means the client skipped some (it can't
	-- show a question twice), so everything before it is stale.
	for i = 1, #sd.queue do
		local pick = sd.queue[i]
		local d = current(pick.m)

		if d and d.questionData.id == pick.q then
			for _ = 1, i do
				table.remove(sd.queue, 1)
			end

			replaying = true
			COOP.log.guard("host dialogue pick", pick.m and origMobilePick or origPick, d, pick.a)
			replaying = false

			return
		end
	end

	while sd.queue[1] and now - sd.queue[1].t > sd.MAX_AGE do
		table.remove(sd.queue, 1)
	end

	if current(false) and not COOP.banner then
		COOP.banner = sd.WAIT_TEXT
	end
end

events:addFunctionReceiver(sd, function()
	sd.queue = {}
	sd.history = {}
end, game.EVENTS.FINISHED_LOAD)

-- The level is over: a joiner's dialogue still open closes (Tim, 2026-11-05: map12 confront_emmett, the joiner sat on a
-- line the host was long past, on top of the results screen, and the host's results waited for it "in a conversation";
-- nothing would ever advance it). Its queued host picks go with it.
events:addFunctionReceiver({}, function()
	local h = G.dialogueHandler

	if session.isClient() and h and h.currentDialogue then
		local d = h.currentDialogue
		COOP.log.info("dialogue: level over, closing " .. tostring(d.questionData and d.questionData.id) .. " (the host is past it)")
		COOP.log.guard("dialogue close at level end", h.reset, h)
		COOP.banner = COOP.banner ~= sd.WAIT_TEXT and COOP.banner or nil
	end

	sd.queue = {}
end, game.EVENTS.LEVEL_FINISHED)

-- A cutscene starting on the host begins a new pick history.
function sd.onCutsceneStarted()
	sd.history = {}
end

-- A client that just loaded the world joins the running cutscene from its start: send the picks so far,
-- its dialogue catches up to where the host is.
session.on("loaded", function()
	if session.isHost() and cutscene.state:getCutscene() then
		for _, pick in ipairs(sd.history) do
			session.send(pick, true)
		end
	end
end)
