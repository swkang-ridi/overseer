-- Agents another machine's Orca runs, such as work handed off to it: read with
-- the `orca` command here, for a project on a host that is also an Orca
-- environment of the same name. Overseer only shows them, and asks Orca to
-- open one when it's clicked: Orca has no command that puts its running
-- terminal in Tern.
local wt = require("./worktrunk")
local Remote = require("./remote")
local Ended = require("./ended")

local M = {}

-- A worktree whose agents all finished longer ago than this isn't listed on
-- its own. One you added yourself always shows its agents.
local RECENT_S = 3 * 86400

-- Orca's states as the panel's.
local STATES = { working = "working", blocked = "waiting", waiting = "waiting" }

local function str(value)
	return if type(value) == "string" and value ~= "" then value else nil
end

-- `result` of `orca worktree ps --json`, as {[path]: { recent, agents }} with
-- the paths of `host`. An agent is { key, name, state?, at?, show }: `at` is
-- when it finished (seconds), `show` the orca arguments that open it.
function M.parse(result, host, now)
	local found = {}
	for _, worktree in (if type(result.worktrees) == "table" then result.worktrees else {}) do
		local path = str(worktree.path)
		local agents, recent = {}, false
		for _, agent in (if type(worktree.agents) == "table" then worktree.agents else {}) do
			local address = str(agent.address)
			local terminal = address ~= nil and string.match(address, "^term_[%w-]+$") ~= nil
			-- A chat has no terminal; its worktree opens instead.
			local target = if terminal then address else type(worktree.address) == "table" and str(worktree.address.worktree)
			if target then
				local state = STATES[agent.state]
				local at = if agent.state == "done" and type(agent.stateStartedAt) == "number"
					then agent.stateStartedAt // 1000 else nil
				recent = recent or state ~= nil or (at ~= nil and now - at <= RECENT_S)
				table.insert(agents, {
					key = str(agent.orcaSessionId) or address or target,
					name = str(agent.conversationName) or str(agent.displayName) or str(agent.agentType) or "Agent",
					-- Orca keeps what you haven't looked at yet per worktree.
					state = state or (if at and worktree.unread == true then "done" else nil), at = at,
					show = if terminal then { "terminal", "switch", "--terminal", target }
						else { "worktree", "activate", "--worktree", target },
				})
			end
		end
		if path and #agents > 0 then found[Remote.join(host, path)] = { recent = recent, agents = agents } end
	end
	return found
end

-- done(parse's result, err, cx); nil without an err when there's no Orca here
-- or it doesn't know the host.
function M.list(project, done)
	local orca = wt.find_executable("orca")
	if not orca then done(nil, nil, nil); return end
	local argv = { orca, "worktree", "ps", "--environment", Remote.label(project), "--limit", "500", "--json" }
	wt.spawn(argv, { timeout_ms = 8000 }, function(result, cx, err)
		if not result then done(nil, err, cx); return end
		local ok, answer = pcall(tern.json.decode, result.stdout)
		if not ok or type(answer) ~= "table" then done(nil, "Orca gave no answer", cx); return end
		if answer.ok ~= true or type(answer.result) ~= "table" then
			local failure = if type(answer.error) == "table" then answer.error else {}
			done(nil, if failure.code == "invalid_argument" then nil else str(failure.message) or "Orca couldn't list its worktrees", cx)
			return
		end
		done(M.parse(answer.result, project.host.name, os.time()), nil, cx)
	end)
end

-- The worktrees to list without being added, for Managed.select.
function M.recent(handoffs)
	local paths = {}
	for path, handoff in handoffs or {} do
		if handoff.recent then paths[path] = true end
	end
	return paths
end

-- Adds `handoff`'s agents to a worktree's row. `rank` says which state counts
-- when there are several.
function M.attach(item, handoff, rank)
	item.handoff = true
	item.tabs = table.clone(item.tabs)
	local now = os.time()
	for _, agent in handoff.agents do
		table.insert(item.tabs, {
			orca = agent.key, name = agent.name, agent = agent.state,
			at = agent.at, ended = if agent.at then Ended.label(now - agent.at) else nil,
			endedAt = if agent.at then os.date("%b %d %H:%M", agent.at) else nil,
		})
		if agent.state and (rank[agent.state] or 0) > (rank[item.agent] or 0) then item.agent = agent.state end
	end
	-- Alone in its worktree, as a handoff is: the worktree's row says it all.
	if not item.session and #item.tabs == 1 then item.only = item.tabs[1] end
end

-- Opens one of a project's agents in Orca here and brings it to the front:
-- the one with `key`, else `path`'s first. done(cx, err)
function M.show(project, handoffs, path, key, done)
	local found
	for at, handoff in handoffs or {} do
		for _, agent in handoff.agents do
			if not found and (if key then agent.key == key else at == path) then found = agent end
		end
	end
	local orca = wt.find_executable("orca")
	if not found or not orca then done(nil, "Orca no longer lists it. Refresh Projects."); return end
	local argv = { orca }
	for _, arg in found.show do table.insert(argv, arg) end
	for _, arg in { "--environment", Remote.label(project), "--json" } do table.insert(argv, arg) end
	wt.spawn(argv, { timeout_ms = 10000 }, function(result, cx)
		local ok, answer = pcall(tern.json.decode, if result then result.stdout else "")
		local shown = ok and type(answer) == "table" and answer.ok == true and type(answer.result) == "table"
		-- Asked, but no Orca window took it.
		if shown and type(answer.result.focus) == "table" then shown = answer.result.focus.navigated == true end
		wt.spawn({ "/usr/bin/open", "-a", "Orca" }, { timeout_ms = 10000 }, function() end)
		done(cx, if shown then nil else "Click it again once Orca is open.")
	end)
end

return M
