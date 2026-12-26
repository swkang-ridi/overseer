-- Goes on with a finished agent of another machine's Orca in Tern: a copy of
-- its conversation, in that agent's own block, on the machine it ran on. A
-- copy, because the original's program still runs in Orca, and two programs
-- can't share one conversation.
local wt = require("./worktrunk")
local Orca = require("./orca")
local Remote = require("./remote")

local M = {}

-- The command that opens a copy of conversation %s, by Orca's name for the
-- agent. Tern draws omp itself and the others as its chat (`tern acp`). A login
-- shell there may not have tern's directory on its PATH.
local TERN = '"$(command -v tern || echo "$HOME/.local/bin/tern")"'
local COMMANDS = {
	claude = TERN .. " acp claude --fork %s",
	codex = TERN .. " acp codex --fork %s",
	omp = "omp --fork=%s",
}

-- Prints the file of the newest conversation of agent `$1` in the worktree at
-- `$0`, passing over copies made here while there's an original.
local LOOKUP = [[
slug() { printf %s "$1" | LC_ALL=C tr -c 'A-Za-z0-9' '-'; }
case "$1" in
	claude) ls -t "$HOME/.claude/projects/$(slug "$0")"/*.jsonl 2>/dev/null ;;
	omp) ls -t "$HOME/.omp/agent/sessions/$(printf %s "${0#"$HOME"}" | tr / -)"/*.jsonl 2>/dev/null ;;
	codex) find "$HOME/.codex/sessions" -type f -name 'rollout-*.jsonl' -mtime -30 -exec sh -c '
		for file; do
			head -n 1 "$file" | LC_ALL=C grep -aF "\"cwd\":\"$0\"" | LC_ALL=C grep -aqv "\"subagent\"" && printf "%s\n" "$file"
		done' "$0" {} + 2>/dev/null | sort -r ;;
esac | {
	case "$1" in claude) copy='"forkedFrom"' ;; omp) copy='"parentSession"' ;; *) copy='"forked_from_id":"' ;; esac
	newest=
	while IFS= read -r file; do
		[ -n "$newest" ] || newest=$file
		head -c 200000 "$file" | LC_ALL=C grep -aqF "$copy" || { newest=$file; break; }
	done
	printf %s "$newest"
}
]]

-- kv `forks`: {[agent key] = { pane, at, path, from }}, the block with an agent's
-- copy and when the agent had last finished then, so a second click shows it
-- again; its worktree, and the session you came from.
local KEY = "forks"

local report, inSession
-- `inSession(cx, project, path, fn)` shows the worktree's session in Tern, making
-- one when there's none, and calls fn(cx, the new session's shell or nil).
function M.init(window)
	report, inSession = window.report, window.inSession
end

-- Whether Tern has a block for the agent.
function M.known(agent)
	return agent.kind ~= nil and COMMANDS[agent.kind] ~= nil
end

-- Whether a click goes on with it here: a copy of one at work would stop at
-- this moment, and work in the same directory beside it.
function M.can(agent)
	return M.known(agent) and agent.state ~= "working" and agent.state ~= "waiting"
end

-- The id in a conversation's file name, checked, since it becomes shell text.
function M.id(file)
	return string.match(file, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)%.jsonl%s*$")
end

function M.command(kind, id)
	return string.format(COMMANDS[kind], id)
end

local function records()
	local value = tern.kv.get(KEY)
	return if type(value) == "table" then value else {}
end

-- The open block with the copy of what the agent said last.
local function opened(cx, agent)
	local record = records()[agent.key]
	if record and record.at == agent.at and cx.session:pane(record.pane) then return record.pane end
	return nil
end

local function remember(cx, agent, record)
	local all = records()
	for key, other in all do
		if not cx.session:pane(other.pane) then all[key] = nil end
	end
	all[agent.key] = record
	tern.kv.set(KEY, all)
end

-- The record of a copy whose block just closed, once; nil for any other pane.
function M.closed(pane)
	local all = records()
	for key, record in all do
		if record.pane == pane then
			all[key] = nil
			tern.kv.set(KEY, all)
			return record
		end
	end
	return nil
end

-- When each agent's copy was asked for, so a double click makes one.
local asked = {}

-- Shows the copy of `agent`, of the worktree at `path`, making it first when
-- there's none. `otherwise(cx, why)` runs when it can't: `why` is nil while the
-- agent is at work after all.
function M.open(cx, project, agent, path, otherwise)
	local pane = opened(cx, agent)
	if pane then
		cx.layout:focus(pane)
		Orca.see(agent.key)
		return
	end
	if asked[agent.key] and tern.now() - asked[agent.key] < 20000 then return end
	asked[agent.key] = tern.now()
	cx:toast("info", "Opening a copy", "The original stays in Orca.")
	-- The panel's list can be two minutes old.
	Orca.busy(project, agent, function(busy, busyCx)
		if busy then
			asked[agent.key] = nil
			if busyCx then otherwise(busyCx, nil) end
			return
		end
		local host, dir = Remote.split(path)
		wt.spawn(Remote.argv(host, { "sh", "-c", LOOKUP, dir, agent.kind }), { timeout_ms = 15000 }, function(result, nextCx, err)
			asked[agent.key] = nil
			if not nextCx then return end
			local id = result and result.status == 0 and M.id(result.stdout)
			if not id then otherwise(nextCx, err or "Its conversation isn't on that machine."); return end
			local from = nextCx.sessions:current().id
			inSession(nextCx, project, path, function(shownCx, shell)
				local there = Remote.find(shownCx, project)
				local block = there and shownCx.hosts:terminal(there.id, { cwd = dir, command = M.command(agent.kind, id) })
				if not block then report(shownCx, "Couldn't open a tab there.", "Copy not opened"); return end
				remember(shownCx, agent, { pane = block, at = agent.at, path = path, from = from })
				Orca.see(agent.key)
				if shell then shownCx.layout:close(shell) end
			end)
		end)
	end)
end

return M
