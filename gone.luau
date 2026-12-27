-- Sessions of worktrees removed outside Overseer. They stay open, flagged
-- Worktree gone, so you can read what an agent last said there. One holding only
-- empty shells has nothing to read, so it's closed and its row goes with it.
local Store = require("./store")
local Remote = require("./remote")
local oplog = require("./oplog")

local M = {}

-- A restored shell sits at its first prompt for a moment before Tern runs its
-- agent again, so a session counts as unused only once it has been for this long.
local UNUSED_MS = 30000
-- An empty shell shows its prompt, which may take two lines.
local PROMPT_LINES = 2
-- Session id -> when it was first seen unused.
local since = {}
-- Until its `window_start`, a window lists one placeholder in place of its
-- sessions, and the first tick's listing comes about 0.1 s before that (measured
-- on Tern 1.0.4). So a session counts as closed only once it has been missing
-- for this long.
local MISSING_MS = 30000
-- Path -> when its session was first found missing.
local missing = {}

-- The window's: cache, close (closeManagedSession) and redraw.
local window
function M.init(with)
	window = with
end

-- Whether the session of the worktree that was at `path` is closed for good;
-- `open`: whether it's among the sessions now.
function M.closed(path, open)
	local from = not open and (missing[path] or tern.now()) or nil
	local over = from ~= nil and tern.now() - from >= MISSING_MS
	missing[path] = if over then nil else from
	return over
end

-- `last` is forgotten when the window restarts (measured on Tern 1.0.4), so
-- what the shell shows is read too (0.1 ms).
local function empty(cx, pane)
	if pane.kind ~= "terminal" or not pane.at_prompt or pane.running or pane.last or pane.exited then return false end
	local shown = cx.session:read(pane.pane, { lines = 60 })
	if type(shown) ~= "table" or not shown.lines or shown.surface or (shown.more or 0) ~= 0 then return false end
	local written = 0
	for _, line in shown.lines do
		if string.find(line, "%S") then written += 1 end
	end
	return written >= 1 and written <= PROMPT_LINES
end

-- Whether a session holds only empty shells. One without a pane to look at doesn't.
local function unused(cx, session)
	local tabs, found = {}, false
	for _, tab in cx.session:tabs() do tabs[tab.id] = tab.session == session end
	for _, pane in cx.session:panes() do
		if pane.tab and tabs[pane.tab] then
			if not empty(cx, pane) then return false end
			found = true
		end
	end
	return found
end

-- Closes the unused ones on this machine, never the one you're in.
function M.sweep(cx)
	local gone = {}
	for id, entry in window.cache do
		for path in entry.gone or {} do
			if not Remote.split(path) then table.insert(gone, { path = path, entry = entry, project = id }) end
		end
	end
	if #gone == 0 then since = {}; return end

	local sessions, bindings = Store.sessionsById(cx), Store.records("sessions")
	local shown, now, seen, closed = cx.sessions:current().id, tern.now(), {}, false
	for _, item in gone do
		local session = Store.boundSession(item.path, sessions, bindings)
		-- The path may have a worktree again since the last listing.
		if session and session.id ~= shown and not session.locked and not tern.fs.exists(item.path) and unused(cx, session.id) then
			local from = since[session.id] or now
			if now - from < UNUSED_MS then
				seen[session.id] = from
			elseif window.close(cx, item.path) then
				item.entry.gone[item.path] = nil
				closed = true
				local project = Store.projectById(item.project)
				oplog.write("info", { op = "worktree", event = "closed", project = project and project.name, path = item.path,
					detail = "removed outside Overseer; closed its session, which held only empty terminals" })
			end
		end
	end
	since = seen
	if closed then window.redraw(cx) end
end

return M
