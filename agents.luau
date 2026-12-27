--!nonstrict
-- Agents and panes in this window: which agents run where, what state they are
-- in, and the rows the panel shows under a worktree.
local Store = require("./store")
local Ended = require("./ended")

-- Agent CLIs recognised in terminals, by program name.
local AGENTS = {
	omp = true, pi = true, claude = true, codex = true, opencode = true, gemini = true,
	aider = true, amp = true, ["cursor-agent"] = true, crush = true, goose = true,
}

-- Whether a shell command line runs an agent CLI, e.g. "omp", "cd x && claude",
-- "FOO=1 /usr/local/bin/codex --resume".
local function runsAgent(line)
	for segment in string.gmatch(line, "[^;&|]+") do
		for word in string.gmatch(segment, "%S+") do
			if not string.find(word, "=", 1, true) then
				if AGENTS[string.match(word, "([^/]+)$")] then return true end
				break
			end
		end
	end
	return false
end

-- Agent turns that ended out of sight: pane id (string) -> "done" | "failed".
-- Kept in kv so a reload doesn't forget them; cleared once the pane's tab is
-- shown, its agent starts again, or the pane closes.
local function finishedAgents()
	return Store.records("agents-finished")
end

local function setFinished(pane, outcome)
	local finished = finishedAgents()
	local key = tostring(pane)
	if finished[key] == outcome then return false end
	finished[key] = outcome
	tern.kv.set("agents-finished", finished)
	return true
end

-- Which state shows when a tab or session holds agents in several: the one
-- that most needs you.
-- "running": idle, but a program it started still runs (another machine's only).
local AGENT_RANK = { waiting = 4, failed = 3, done = 2, working = 1, running = 1 }

-- The one of two states (nil: none) that needs you more.
local function urgent(a, b)
	return if (AGENT_RANK[b] or 0) > (AGENT_RANK[a] or 0) then b else a
end

-- Agent activity in this window, per session id (as a string) and per
-- pane id: "waiting" (it asked you something), "failed" or "done"
-- (its turn ended while you looked elsewhere), or "working".
-- Native agent blocks such as omp report their state;
-- their `busy` stays set while they sit idle, so it isn't consulted for them.
-- Agent CLIs in plain terminals only report progress, which Tern exposes as
-- `busy` (a CLI that hasn't reported progress yet counts as busy while it runs).
-- One callback's view of the window's panes, tabs and agents, so a draw
-- fetches each list once. A callback gets a fresh `cx`, so keying by it
-- scopes the snapshot to one; the age limit keeps it honest should a `cx`
-- ever be reused.
local SNAPSHOT_MS = 100
local snapshots = setmetatable({}, { __mode = "k" })

-- Agents' states. cx.agents:list() takes 7 to 20 ms (measured in 2.4.3; it
-- also returns every agent's last reply), while the pane list takes 0.1 ms and already says which
-- agent blocks exist and where. So states come from agent_state events, and
-- the full list is only read for agents no event has covered yet (those open
-- before this load) and every AGENT_RECONCILE_MS, in case an event was missed.
-- A pane the full list didn't report is recorded as false.
local AGENT_RECONCILE_MS = 30000
local agentStates = {}
local agentCwds = {}
-- Idle omp agents' session files, by pane id (see ended.luau).
local sessionFiles = {}
local agentsListedAt = -AGENT_RECONCILE_MS

-- Reads the full agent list. The tick does it every AGENT_RECONCILE_MS in a
-- callback of its own, not in a draw: with a draw's own work it came close
-- to the 50 ms budget.
local function listAgents(cx, panes)
	agentStates, agentCwds, sessionFiles = {}, {}, {}
	for _, pane in panes do
		if pane.kind == "agent" then agentStates[pane.pane] = false end
	end
	for _, agent in cx.agents:list() do
		agentStates[agent.pane], agentCwds[agent.pane] = agent.state, agent.cwd
		if agent.state == "idle" then sessionFiles[agent.pane] = agent.omp_session_file end
	end
	agentsListedAt = tern.now()
end

local function agentBlocks(cx, panes)
	for _, pane in panes do
		if pane.kind == "agent" and agentStates[pane.pane] == nil then
			listAgents(cx, panes)
			break
		end
	end
	local list = {}
	for _, pane in panes do
		local state = pane.kind == "agent" and agentStates[pane.pane]
		if state then
			local cwd = if pane.cwd and pane.cwd ~= "" then pane.cwd else agentCwds[pane.pane]
			table.insert(list, { pane = pane.pane, state = state, cwd = cwd })
		end
	end
	return list
end

local function snapshot(cx)
	local found = snapshots[cx]
	if not found or tern.now() - found.at > SNAPSHOT_MS then
		local panes = cx.session:panes()
		found = { panes = panes, tabs = cx.session:tabs(), agents = agentBlocks(cx, panes), at = tern.now() }
		snapshots[cx] = found
	end
	return found
end

local function agentActivity(cx)
	local seen = snapshot(cx)
	local tabSession = {}
	for _, tab in seen.tabs do tabSession[tab.id] = tostring(tab.session) end
	local activity = { sessions = {}, panes = {} }
	local function mark(pane, tab, state)
		activity.panes[pane] = state
		local session = tabSession[tab] or ""
		if (AGENT_RANK[activity.sessions[session]] or 0) < AGENT_RANK[state] then activity.sessions[session] = state end
	end
	local finished = finishedAgents()
	local panesById = {}
	for _, pane in seen.panes do panesById[pane.pane] = pane end
	for _, agent in seen.agents do
		local state = if agent.state == "waiting_input" then "waiting"
			elseif agent.state == "working" then "working"
			else finished[tostring(agent.pane)]
		local info = state and panesById[agent.pane]
		if info and info.tab then mark(agent.pane, info.tab, state) end
	end
	for _, pane in seen.panes do
		if pane.kind ~= "agent" and not activity.panes[pane.pane] and pane.busy and pane.running
			and pane.tab and runsAgent(pane.running.line) then
			mark(pane.pane, pane.tab, "working")
		end
	end
	return activity
end

-- The rows under a worktree: one per terminal, agent or other content pane, so
-- every side of a split is listed. Plugin blocks and canvases, such as this
-- navigator, only stand in for a tab that holds nothing else.
local function tabRows(cx, activity)
	local seen = snapshot(cx)
	local panesByTab = {}
	for _, pane in seen.panes do
		if pane.tab then
			panesByTab[pane.tab] = panesByTab[pane.tab] or {}
			table.insert(panesByTab[pane.tab], pane)
		end
	end
	local agentPanes = {}
	for _, agent in seen.agents do
		if agent.state ~= "exited" then agentPanes[agent.pane] = true end
	end
	local ended, now = Ended.records(), os.time()
	local rows = {}
	for _, tab in seen.tabs do
		local key = tostring(tab.session)
		rows[key] = rows[key] or {}
		local content = {}
		for _, pane in panesByTab[tab.id] or {} do
			if pane.kind ~= "plugin" and pane.kind ~= "canvas" then table.insert(content, pane) end
		end
		local named = tab.name ~= nil and tab.name ~= ""
		if #content == 0 then
			table.insert(rows[key], {
				pane = tab.pane, busy = tab.busy,
				name = if named then tab.name elseif tab.title and tab.title ~= "" then tab.title else "Terminal",
			})
		end
		for _, pane in content do
			local title = pane.title
			if not title or title == "" then title = if pane.running then pane.running.line else pane.program end
			local state = activity.panes[pane.pane]
			local at = state ~= "working" and state ~= "waiting" and Ended.at(ended, pane.pane)
			table.insert(rows[key], {
				pane = pane.pane, agentPane = if agentPanes[pane.pane] then pane.pane else nil,
				-- A tab's own name can't tell the sides of its split apart.
				name = if named and #content == 1 then tab.name elseif title and title ~= "" then title else "Terminal",
				agent = state,
				at = at or nil, ended = if at then Ended.label(now - at) else nil,
				endedAt = if at then os.date("%b %d %H:%M", at) else nil,
				-- An agent block stays busy even while idle; its state says more.
				busy = pane.busy == true and pane.kind ~= "agent",
			})
		end
	end
	return rows
end

-- An agent_state event: `state` is the pane's agent's state now.
local function setState(pane, state)
	agentStates[pane] = state
end

-- Whether the full list is due again; asking counts as reading it.
local function due()
	if tern.now() - agentsListedAt < AGENT_RECONCILE_MS then return false end
	agentsListedAt = tern.now()
	return true
end

return {
	AGENT_RANK = AGENT_RANK,
	agentActivity = agentActivity,
	finishedAgents = finishedAgents,
	listAgents = listAgents,
	runsAgent = runsAgent,
	sessionFiles = function() return sessionFiles end,
	setFinished = setFinished,
	snapshot = snapshot,
	tabRows = tabRows,
	setState = setState,
	due = due,
	urgent = urgent,
}
