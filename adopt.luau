-- Work handed off to another machine's Tern: a session there with an agent in
-- one of a remote project's worktrees, started by a script or another agent and
-- not from the panel. Tern lists such a session here as soon as it starts, so
-- its worktree joins the panel and opens that session, agent at work included.
local Store = require("./store")
local Agents = require("./agents")
local Remote = require("./remote")
local Managed = require("./managed")
local oplog = require("./oplog")

local M = {}

-- The window's cache and functions: cache, findWorktree, relist, refresh, redraw.
local window
function M.init(with)
	window = with
end

-- Sessions whose directory no listing had, by id: each asks for one new
-- listing, as the worktree may be newer than the last.
local asked = {}

-- The worktree of `trees` that `path` is in: the innermost one.
local function treeAt(trees, path)
	local best = nil
	for _, tree in trees do
		if (path == tree.path or string.sub(path, 1, #tree.path + 1) == tree.path .. "/") and (not best or #tree.path > #best.path) then
			best = tree
		end
	end
	return best
end

-- The directories agents run in, by session.
local function agentDirs(cx)
	local seen = Agents.snapshot(cx)
	local native, sessionOf, dirs = {}, {}, {}
	for _, agent in seen.agents do
		if agent.state ~= "exited" then native[agent.pane] = agent.cwd or "" end
	end
	for _, tab in seen.tabs do sessionOf[tab.id] = tab.session end
	for _, pane in seen.panes do
		local dir = native[pane.pane]
		if not dir and pane.kind ~= "agent" and Agents.runsAgent(if pane.running then pane.running.line else pane.program or "") then
			dir = pane.cwd
		end
		local session = pane.tab and sessionOf[pane.tab]
		if session and dir and string.sub(dir, 1, 1) == "/" then
			dirs[session] = dirs[session] or {}
			table.insert(dirs[session], dir)
		end
	end
	return dirs
end

-- Looks for them in every remote project: { [path] = { id, host, project } } to
-- bind, and whether a session asks for a new listing. `cache` is the window's,
-- `hidden(projectId)` the worktrees you took out of the panel.
function M.find(cx, projects, cache, hidden)
	local found, stale = {}, false
	local remote = {}
	for _, project in projects do
		local entry = cache[project.id]
		local host = project.host and entry and entry.listed and Remote.find(cx, project)
		if host then table.insert(remote, { project = project, entry = entry, host = host.id, hidden = hidden(project.id) }) end
	end
	if #remote == 0 then return found, stale end

	local sessions, bindings, bound = Store.sessionsById(cx), Store.records("sessions"), {}
	for path in bindings do
		local session = Store.boundSession(path, sessions, bindings)
		if session then bound[session.id] = true end
	end
	for id, dirs in agentDirs(cx) do
		local session = sessions[tostring(id)]
		if not session or bound[id] then continue end
		local onHost, known = false, false
		for _, at in remote do
			if at.host ~= session.host then continue end
			onHost = true
			for _, dir in dirs do
				local tree = treeAt(at.entry.listed, Remote.join(at.project.host.name, dir))
				known = known or tree ~= nil
				if tree and not tree.is_main and not at.hidden[tree.path] and not found[tree.path]
					and not Store.boundSession(tree.path, sessions, bindings) then
					found[tree.path] = { id = session.id, host = session.host, project = at.project.id }
					break
				end
			end
		end
		if onHost and not known and not asked[id] then
			asked[id], stale = true, true
		end
	end
	return found, stale
end

-- Lists and binds what M.find finds. A worktree already listed, as one of
-- Orca's handoffs is, is only bound: it leaves the panel when they would.
function M.sync(cx)
	local found, stale = M.find(cx, Store.projects(), window.cache, Managed.hidden)
	if next(found) then
		local bindings, changed = Store.records("sessions"), {}
		for path, session in found do bindings[path] = session end
		tern.kv.set("sessions", bindings)
		for path, session in found do
			local project = Store.projectById(session.project)
			oplog.write("info", { op = "session", event = "found", project = project.name, path = path })
			if not window.findWorktree(path) then
				Managed.show(project.id, path, true)
				changed[project.id] = project
			end
		end
		for _, project in changed do window.relist(cx, project) end
		window.redraw(cx)
	elseif stale then
		for _, entry in window.cache do
			if entry.remote then entry.nextAt = nil end
		end
		window.refresh(cx, nil, true)
	end
end

return M
