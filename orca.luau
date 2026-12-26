-- Agents another machine's Orca runs, such as work handed off to it: read with
-- the `orca` command here, for a project on a host that is also an Orca
-- environment of the same name. Orca has no command that puts its running
-- terminal in Tern, so a click opens a copy (fork.luau) or shows the
-- conversation (conversation.luau).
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
-- the paths of `host`. An agent is { key, name, kind?, state?, at?, id?,
-- terminal?, show }: `kind` is Orca's name for its program, `at` when it
-- finished (seconds), `id` its Orca session, `terminal` its handle (a chat has
-- none), `show` the orca arguments that open it.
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
					id = str(agent.orcaSessionId), kind = str(agent.agentType), terminal = if terminal then address else nil,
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

-- Runs `orca` with `args` for the project's host: done(result, err, cx, code).
local function run(project, args, done)
	local orca = wt.find_executable("orca")
	if not orca then done(nil, "Orca isn't installed on this Mac.", nil, "missing"); return end
	local argv = { orca }
	for _, arg in args do table.insert(argv, arg) end
	for _, arg in { "--environment", Remote.label(project), "--json" } do table.insert(argv, arg) end
	wt.spawn(argv, { timeout_ms = 15000 }, function(result, cx, err)
		if not result then done(nil, err, cx); return end
		local ok, answer = pcall(tern.json.decode, result.stdout)
		if not ok or type(answer) ~= "table" then done(nil, "Orca gave no answer", cx); return end
		if answer.ok == true and type(answer.result) == "table" then done(answer.result, nil, cx); return end
		local failure = if type(answer.error) == "table" then answer.error else {}
		done(nil, str(failure.message) or "Orca refused", cx, str(failure.code))
	end)
end

-- done(parse's result, err, cx); nil without an err when there's no Orca here
-- or it doesn't know the host.
function M.list(project, done)
	run(project, { "worktree", "ps", "--limit", "500" }, function(result, err, cx, code)
		if result then done(M.parse(result, project.host.name, os.time()), nil, cx); return end
		done(nil, if code == "missing" or code == "invalid_argument" then nil else err, cx)
	end)
end

-- Orca cuts every message at 1200 characters. Claude's own record on that
-- machine, by the worktree's path, has them whole; `$0` is that path.
local CUT = "… (truncated)"
local TRANSCRIPT = [[
dir="$HOME/.claude/projects/$(printf %s "$0" | LC_ALL=C tr -c 'A-Za-z0-9' '-')"
ls -t "$dir"/*.jsonl 2>/dev/null | head -n 3 | while IFS= read -r file; do
	LC_ALL=C grep -a '"type":"assistant"' "$file" | LC_ALL=C grep -a '"type":"text"' | tail -n 40
done
]]
-- What's left of a cut message -> the whole of it, or false when it isn't in
-- the record, so each is looked for once.
local whole = {}

local function trim(text)
	return string.match(text, "^%s*(.-)%s*$")
end

-- What's left of an agent's cut message; nil for any other entry.
local function cutText(entry)
	if entry.role == "user" or type(entry.text) ~= "string" or string.sub(entry.text, -#CUT) ~= CUT then return nil end
	return trim(string.sub(entry.text, 1, -#CUT - 1))
end

-- Puts whole messages in `entries` from the lines of a transcript.
function M.complete(entries, lines)
	local texts = {}
	for line in string.gmatch(lines, "[^\n]+") do
		local ok, record = pcall(tern.json.decode, line)
		local content = ok and type(record) == "table" and type(record.message) == "table" and record.message.content
		for _, part in (if type(content) == "table" then content else {}) do
			if type(part) == "table" and part.type == "text" and type(part.text) == "string" then table.insert(texts, trim(part.text)) end
		end
	end
	for _, entry in entries do
		local start = cutText(entry)
		if start and whole[start] == nil then
			whole[start] = false
			for _, text in texts do
				if string.sub(text, 1, #start) == start then whole[start] = text end
			end
		end
		if start and whole[start] then entry.text = whole[start] end
	end
end

-- The newest `limit` entries of the conversation of an agent in the worktree at
-- `path`: done(result, err, cx).
function M.read(project, agent, path, limit, done)
	run(project, { "agent", "read", agent.id or agent.key, "--limit", tostring(limit) }, function(result, err, cx)
		local entries = if result and type(result.entries) == "table" then result.entries else {}
		local unknown = false
		for _, entry in entries do
			local start = cutText(entry)
			unknown = unknown or (start ~= nil and whole[start] == nil)
		end
		local host, dir = Remote.split(path)
		if not unknown or result.agent ~= "claude" or not host then
			M.complete(entries, "")
			done(result, err, cx)
			return
		end
		wt.spawn(Remote.argv(host, { "sh", "-c", TRANSCRIPT, dir }), { timeout_ms = 15000 }, function(record, nextCx)
			-- Without the record they stay cut, and the next read tries again.
			if record and record.status == 0 then M.complete(entries, record.stdout) end
			done(result, nil, nextCx or cx)
		end)
	end)
end

-- Whether an agent is at work or waiting for you right now: done(busy, cx).
-- Not when Orca can't say. `agent show` tells it as the list does; `agent read`
-- says done once it has answered, though a shell it started still runs.
function M.busy(project, agent, done)
	run(project, { "agent", "show", agent.id or agent.key }, function(result, _err, cx)
		local busy = false
		for _, place in (if result and type(result.places) == "table" then result.places else {}) do
			busy = busy or STATES[place.state] ~= nil
		end
		done(busy, cx)
	end)
end

-- Sends an agent what you typed, as typing it in Orca would: done(ok, err, cx).
-- Orca refuses while the agent shows a permission question.
function M.send(project, agent, text, done)
	local args = if agent.terminal then { "terminal", "send", "--terminal", agent.terminal, "--text", text, "--enter" }
		else { "agent", "send", "--id", agent.key, "--text", text }
	run(project, args, function(result, err, cx, code)
		if code == "agent_prompt_blocked" then err = "It's asking for a permission. Answer that in Orca." end
		done(result ~= nil, err, cx)
	end)
end

-- When you last read each agent's conversation in Tern: kv `orca-seen`,
-- {[key] = seconds}. Orca doesn't hear of it, so the panel drops `Done` itself.
local SEEN = "orca-seen"
function M.seen()
	local value = tern.kv.get(SEEN)
	return if type(value) == "table" then value else {}
end

function M.see(key)
	local all, now = M.seen(), os.time()
	for other, at in all do
		if now - at > 30 * 86400 then all[other] = nil end
	end
	all[key] = now
	tern.kv.set(SEEN, all)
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
-- when there are several; `seen` is M.seen's.
function M.attach(item, handoff, rank, seen)
	item.handoff = true
	item.tabs = table.clone(item.tabs)
	local now = os.time()
	for _, agent in handoff.agents do
		local state = agent.state
		if state == "done" and (seen[agent.key] or 0) >= agent.at then state = nil end
		table.insert(item.tabs, {
			orca = agent.key, name = agent.name, agent = state,
			at = agent.at, ended = if agent.at then Ended.label(now - agent.at) else nil,
			endedAt = if agent.at then os.date("%b %d %H:%M", agent.at) else nil,
		})
		if state and (rank[state] or 0) > (rank[item.agent] or 0) then item.agent = state end
	end
	-- A handoff's one agent names its worktree, also once a session is open.
	if #handoff.agents == 1 then item.agentName = handoff.agents[1].name end
	-- Alone in its worktree, as a handoff is: the worktree's row says it all.
	if not item.session and #item.tabs == 1 then item.only = item.tabs[1] end
end

-- The agent with `key`, else `path`'s first, and its worktree's path.
function M.find(handoffs, path, key)
	for at, handoff in handoffs or {} do
		for _, agent in handoff.agents do
			if if key then agent.key == key else at == path then return agent, at end
		end
	end
	return nil, nil
end

-- Opens an agent in Orca here and brings Orca to the front: done(cx, err).
function M.show(project, agent, done)
	run(project, agent.show, function(result, _err, cx)
		-- Asked, but no Orca window took it.
		local shown = result ~= nil and (type(result.focus) ~= "table" or result.focus.navigated == true)
		wt.spawn({ "/usr/bin/open", "-a", "Orca" }, { timeout_ms = 10000 }, function() end)
		done(cx, if shown then nil else "Click it again once Orca is open.")
	end)
end

return M
