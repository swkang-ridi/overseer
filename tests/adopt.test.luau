-- Sessions with an agent that something else started on another machine's Tern.
local stub = require("./stub")
local Adopt = require("./adopt")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what, tostring(got), tostring(want))) end
end

local HOST = { name = "me@devbox", address = "me@key" }
local PROJECTS = { { id = "local" }, { id = "far", host = HOST } }
local ROOT = "ssh://me@devbox/home/me/"
local cache = {
	["local"] = { listed = { { path = "/home/me/repo.task" } } },
	far = { listed = {
		{ path = ROOT .. "repo", is_main = true }, { path = ROOT .. "repo.task" }, { path = ROOT .. "repo.task-2" },
		{ path = ROOT .. "repo/.trees/in" },
	} },
}
local hidden = {}

-- One tab per session: { id, dir, agent state or a terminal's command line, host }.
local function window(sessions)
	local cx = { seen = { agents = {}, panes = {}, tabs = {} } }
	local list = {}
	for index, item in sessions do
		table.insert(list, { id = item[1], host = item[4] or 1 })
		table.insert(cx.seen.tabs, { id = index, session = item[1] })
		local native = item[3] == "working" or item[3] == "idle" or item[3] == "exited"
		if native then table.insert(cx.seen.agents, { pane = index, state = item[3], cwd = item[2] }) end
		table.insert(cx.seen.panes, { pane = index, tab = index, cwd = item[2], kind = if native then "agent" else "terminal",
			program = "zsh", running = if not native and item[3] then { line = item[3] } else nil })
	end
	cx.sessions = { list = function() return list end }
	cx.hosts = { list = function() return {
		{ id = 0, kind = "local", state = "connected" },
		{ id = 1, kind = "remote", state = "connected", address = HOST.address },
	} end }
	return cx
end

local function find(sessions)
	local found, stale = Adopt.find(window(sessions), PROJECTS, cache, function() return hidden end)
	local paths = {}
	for path, session in found do
		equal(session.project, "far", "project")
		equal(session.host, 1, "host")
		table.insert(paths, string.sub(path, #ROOT + 1) .. "=" .. session.id)
	end
	table.sort(paths)
	return table.concat(paths, " "), stale
end

equal(find({ { 5, "/home/me/repo.task", "working" } }), "repo.task=5", "an agent at work")
equal(find({ { 5, "/home/me/repo.task/src", "claude --resume" } }), "repo.task=5", "one in a terminal, further in")
equal(find({ { 5, "/home/me/repo.task-2", "idle" } }), "repo.task-2=5", "not the worktree whose name it starts with")
equal(find({ { 5, "/home/me/repo/.trees/in", "idle" } }), "repo/.trees/in=5", "inside the primary checkout")
equal(find({ { 5, "/home/me/repo", "working" } }), "", "the primary checkout")
equal(find({ { 5, "/home/me/repo.task" } }), "", "a shell")
equal(find({ { 5, "/home/me/repo.task", "exited" } }), "", "an agent that's gone")
equal(find({ { 5, "/home/me/repo.task", "working", 0 } }), "", "the same path on this Mac")

hidden[ROOT .. "repo.task"] = true
equal(find({ { 5, "/home/me/repo.task", "working" } }), "", "taken out of the panel")
hidden = {}

stub.tern.kv.set("sessions", { [ROOT .. "repo.task"] = { id = 5, host = 1 } })
equal(find({ { 5, "/home/me/repo.task-2", "working" } }), "", "a session that has its worktree keeps it")
equal(find({ { 5, "/home/me/repo.task" }, { 6, "/home/me/repo.task", "working" } }), "", "a worktree that has its session keeps it")
equal(find({ { 6, "/home/me/repo.task", "working" } }), "repo.task=6", "a new one once the old is gone")

local _, stale = find({ { 7, "/home/me/repo.new", "working" } })
equal(stale, true, "a worktree newer than the listing asks for another")
_, stale = find({ { 7, "/home/me/repo.new", "working" } })
equal(stale, false, "once")
print("adopt: ok")
