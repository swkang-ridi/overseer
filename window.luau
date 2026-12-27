--!nonstrict
local wt = require("./worktrunk")
local view = require("./view")
local visualize = require("./visualize")
local budget = require("./budget")
local oplog = require("./oplog")
local omplink = require("./omplink")
local Prefs = require("./prefs")
local windows = require("./windows")
local awake = require("./awake")
local Store = require("./store")
local Agents = require("./agents")
local Rails = require("./rails")
local Picker = require("./picker")
local Managed = require("./managed")
local Remote = require("./remote")
local Ended = require("./ended")
local Sort = require("./sort")
local Adopt = require("./adopt")
local Pulls = require("./pulls")
local Gone = require("./gone")
local Groups = require("./groups")

local cache = {}
-- Helper liveness probes: job id -> true while `kill -0` runs; dead[id] once it failed.
local probing, dead = {}, {}
-- Running jobs' receipt watchers: job id -> { child } (see watchJob).
local watchers = {}
local rendered = {}
local collapsed = {}
local confirmation
-- The toast with a button the panel is showing (see notify): { n, at, text, sub, tone, action, label }.
local notice
local NOTICE_KEEP_S = 6
local problem
local lastRefresh = -15000
-- When ↻ started spinning for an explicit refresh (tern.now() ms), or nil.
local spinning = nil
local sequence = 0
-- The Linear CLI's workspace, for projects without one of their own: nil until
-- looked up, false when unavailable (↻ tries again).
local linearDefault
-- Defined with the jobs; launching one starts its watcher.
local watchJob
-- Until when Tern paused each of Overseer's hooks (tern.now() ms), from the
-- `budget` event; a resumed hook records when it resumed. Every timer waits
-- out a pause (5 s, doubling on repeats to 5 min), so while one lasts, clicks,
-- commands, follows and the draws they ask for run in the callback at hand
-- instead of a timer (see userAction, redraw and followFrom).
local pausedUntil = {}
local function timerPaused()
	return tern.now() < (pausedUntil.timer or 0)
end

-- Work still waiting on a process result (a listing, a PR lookup, ↻'s spin) is
-- marked with when it started. A result callback Tern cuts short never clears
-- its mark, so a mark this much older than the start, or than the process
-- hook's last pause, is lost and the work may start again. While the process
-- hook is paused, results wait for it, so nothing counts as lost.
local LOST_MS = 30000
local function lost(since)
	return tern.now() - math.max(since, pausedUntil.process or 0) > LOST_MS
end

local function localHost(cx)
	return cx.hosts:current().kind == "local"
end

-- Tabs open on the shown host: before one that must be on this machine.
local function goLocal(cx)
	if not localHost(cx) then cx.hosts:switch("local") end
end

-- Keep variable labels short without cutting a UTF-8 character.
local function notificationLabel(label)
	if utf8.len(label) <= 32 then return label end
	return label:sub(1, utf8.offset(label, 32) - 1) .. "…"
end

local function report(cx, text, title)
	problem = tostring(text)
	tern.log.warn(problem)
	local description = if #problem <= 40 and not problem:find("[\r\n]")
		then problem else "See Tern’s log for details."
	cx:toast("error", title or "Action failed", description)
end

local function activeWorktree(cx)
	local current = cx.sessions:current()
	for path, binding in Store.records("sessions") do
		if binding.id == current.id and binding.host == current.host then
			local project = Store.projectById(binding.project)
			if project then return project, { path = path } end
		end
	end
	return nil, nil
end

-- Deletions being checked before they start or before their changes are
-- shown: path -> request. In memory only; a reload just drops the check. One on
-- another machine stays here, `running`, until it's done.
local removalChecks = {}

local function removing(path, jobs)
	if removalChecks[path] and removalChecks[path].running then return true end
	for _, job in jobs or Store.records("jobs") do
		if job.kind == "remove" and job.path == path then return true end
	end
	return false
end

-- Creations' progress, read from their setup tab (see trackCreations): job
-- id -> { step, asking, needsYou, quiet, changedAt, ... }. In memory only.
local progress = {}

-- The first Linear-style ticket id in a branch name: feature/ENG-123-fix → ENG-123.
-- Uppercase only, so names like chore/stage-1 aren't mistaken for tickets.
local function ticketOf(branch)
	return branch and string.match(branch, "%f[%w](%u[%u%d]*%-%d+)%f[%W]")
end

-- The worktree's Linear ticket and its link, in the project's workspace or the CLI's.
local function ticketFor(project, worktree)
	local workspace = project.linear or linearDefault
	local id = workspace and not worktree.is_main and ticketOf(worktree.branch)
	if not id then return nil end
	return { id = id, url = "https://linear.app/" .. workspace .. "/issue/" .. id }
end

local function model(cx)
	local sessions = Store.sessionsById(cx)
	local names = Store.records("worktree-names")
	local bindings, jobs = Store.records("sessions"), Store.records("jobs")
	local prefs = Prefs.get()
	local iceboxOn = prefs.icebox
	-- Ice Box off: parked worktrees show in place; their marks stay for turning it back on.
	local icebox = if iceboxOn then Store.records("icebox") else {}
	local showIcebox = tern.kv.get("show-icebox") ~= false
	local folded = Store.records("folded")
	local activity = Agents.agentActivity(cx)
	local tabs = Agents.tabRows(cx, activity)
	local agents = Rails.worktreeAgents(cx)
	local others = windows.others(cx)
	local rails = Rails.railsState()
	local seen = false
	-- Creations in progress, by project and branch, and the parents of sub-worktrees among them.
	local creating, creatingParents = {}, {}
	for id, job in jobs do
		if job.kind == "create" and job.branch and job.project then
			local state = progress[id] or {}
			creating[job.project] = creating[job.project] or {}
			creating[job.project][job.branch] = {
				pane = job.pane, label = job.displayName or job.branch, step = state.step, parent = job.parent,
				elapsed = math.max(0, os.time() - (job.started or os.time())),
				needsYou = state.needsYou == true, asking = state.asking == true, quiet = state.quiet,
			}
			if job.parent then
				creatingParents[job.project] = creatingParents[job.project] or {}
				creatingParents[job.project][job.branch] = job.parent
			end
		end
	end
	local result = {
		projects = {}, collapsed = collapsed, confirmation = confirmation,
		showIcebox = showIcebox, iceboxEnabled = iceboxOn, refreshing = spinning ~= nil,
		awake = awake.state(), deleteBranches = prefs.deleteBranches,
		-- Kept a little past the toast's own 5.2 s, then dropped from the view.
		notice = if notice and os.time() - notice.at < NOTICE_KEEP_S then notice else nil,
	}
	local current = cx.sessions:current()
	local rows = {}
	for _, project in Store.projects() do
		local entry = cache[project.id]
		-- Agent coordination is opt-in per repository; off, none of its marks show.
		local coordinating = entry ~= nil and entry.coordination == true
		local row = {
			id = project.id, name = project.name, path = project.path, base = project.base,
			loading = not entry or entry.loading ~= nil, error = entry and entry.error, worktrees = {}, hiddenIced = 0,
			total = entry and entry.worktrees and #entry.worktrees or 0,
			host = project.host and Remote.label(project), offline = not Remote.connected(cx, project),
			sort = project.sort, group = project.group,
			coordination = coordinating, coordinationKnown = entry ~= nil and entry.coordination ~= nil,
		}
		local ownerOf = Rails.owners(entry, creatingParents[project.id])
		local items, byPath = {}, {}
		local otherPrs = if entry then Pulls.others(entry) else {}
		for _, worktree in (entry and entry.worktrees or {}) do
			local item = table.clone(worktree)
			item.deleting = removing(worktree.path, jobs)
			item.checking = removalChecks[worktree.path] ~= nil
			item.displayName = names[project.id] and names[project.id][worktree.path]
			item.pr = not worktree.is_main and worktree.branch and entry.prs and entry.prs[worktree.branch] or nil
			item.otherPrs = otherPrs[worktree.path]
			item.ticket = ticketFor(project, worktree)
			item.parentLink = worktree.branch and entry.parents and entry.parents[worktree.branch] or nil
			local session = Store.boundSession(worktree.path, sessions, bindings)
			item.session, item.tabs = session, session and tabs[tostring(session.id)] or {}
			item.agent = session and activity.sessions[tostring(session.id)]
			-- Its agent may have finished its turn, or only be watching.
			item.programs = entry.programs and entry.programs[worktree.path]
			if item.programs and not (Agents.AGENT_RANK[item.agent] and item.agent ~= "done") then
				item.agent = "running"
				for _, tab in item.tabs do
					if tab.agentPane and (not tab.agent or tab.agent == "done") then tab.agent = "running"; break end
				end
			end
			item.active = session ~= nil and session.id == current.id
			if item.active then result.activePath = worktree.path end
			item.iced = not worktree.is_main and icebox[project.id] ~= nil and icebox[project.id][worktree.path] == true
			item.iceboxEnabled = iceboxOn
			item.folded = folded[project.id] ~= nil and folded[project.id][worktree.path] == true
			item.prLabel = prefs.prLabel
			item.remote = project.host ~= nil
			item.coordination = coordinating
			item.lead = if coordinating then Rails.leadOf(entry, worktree, agents, others) else nil
			item.agentCount = #(agents[worktree.path] or {})
			-- Git lists a new worktree while its setup may still be running.
			item.creating = worktree.branch and creating[project.id] and creating[project.id][worktree.branch] or nil
			if item.creating then item.creating.listed = true end
			-- Looking at a worktree's session is reading what Overseer told it.
			if item.active and rails.unread[worktree.path] then
				rails.unread[worktree.path], seen = nil, true
			end
			item.unread = if coordinating then rails.unread[worktree.path] else nil
			table.insert(items, item)
			byPath[worktree.path] = item
		end
		for _, item in items do row.agent = Agents.urgent(row.agent, item.agent) end
		items = Sort.order(items, ownerOf, project.sort, entry and entry.created)
		-- Sub-worktrees go under their owner, Ice Box ones last. An iced owner
		-- parks its sub-worktrees with it; the active one always shows.
		for _, item in items do
			local owner = ownerOf[item.path] and byPath[ownerOf[item.path]]
			if owner then
				owner.family = owner.family or {}
				table.insert(owner.family, item)
				item.owned = true
				if item.active then owner.activeChild = true end
				local checkin = rails.checkin[item.path]
				-- Wall-clock seconds only (values from before that change are ignored).
				item.checkin = if coordinating and type(checkin) == "number" and checkin > 1e9 then Ended.ago(checkin) else nil
			end
		end
		-- The overseer badge marks where Overseer's messages for a family land:
		-- the parent's session. A sub-worktree's session still gets its parent's
		-- moves and your briefs, but needs no badge; with several sessions, the
		-- one without "Make overseer session" in its menu is it.
		for _, item in items do
			for _, tab in item.tabs do
				tab.lead = item.lead ~= nil and tab.agentPane == item.lead and item.family ~= nil
				tab.canLead = coordinating and tab.agentPane ~= nil and tab.agentPane ~= item.lead and item.agentCount > 1
			end
		end
		if seen then tern.kv.set("rails", rails) end
		local iced = {}
		for _, item in items do
			if not ownerOf[item.path] then
				local shown, shownIced = {}, {}
				for _, child in (item.family or {}) do
					local parked = child.iced or item.iced
					if not parked then
						table.insert(shown, child)
					elseif showIcebox or child.active then
						table.insert(shownIced, child)
					else
						row.hiddenIced += 1
					end
					if (Agents.AGENT_RANK[child.agent] or 0) > (Agents.AGENT_RANK[item.childAgent] or 0) then item.childAgent = child.agent end
				end
				for _, child in shownIced do table.insert(shown, child) end
				item.family = nil
				if #shown > 0 then item.children = shown end
				if not item.iced then
					table.insert(row.worktrees, item)
				elseif showIcebox or item.active or item.activeChild then
					-- The active worktree stays visible even while the Ice Box is hidden.
					table.insert(iced, item)
				else
					row.hiddenIced += 1 + #shown
				end
			end
		end
		-- Ice Box worktrees sink to the bottom, keeping their relative order.
		for _, item in iced do table.insert(row.worktrees, item) end
		-- A creation Worktrunk hasn't listed yet gets its row right away: under
		-- the worktree it's a sub-worktree of, else after the primary checkout.
		local pendingRows = {}
		for branch, state in (creating[project.id] or {}) do
			if not state.listed then
				table.insert(pendingRows, {
					path = "creating:" .. branch, branch = branch, creating = state, tabs = {},
					displayName = if state.label ~= branch then state.label else nil,
				})
			end
		end
		table.sort(pendingRows, function(a, b) return a.branch < b.branch end)
		local at = if row.worktrees[1] and row.worktrees[1].is_main then 2 else 1
		for _, pending in pendingRows do
			local parent
			for _, item in items do
				if item.branch and item.branch == pending.creating.parent then parent = item; break end
			end
			local owner = parent and (byPath[ownerOf[parent.path]] or parent)
			if owner and table.find(row.worktrees, owner) then
				owner.children = owner.children or {}
				table.insert(owner.children, 1, pending)
			else
				table.insert(row.worktrees, at, pending)
				at += 1
			end
		end
		-- Sessions of worktrees removed outside Overseer stay flagged until closed.
		local gonePaths = {}
		for path in (entry and entry.gone or {}) do table.insert(gonePaths, path) end
		table.sort(gonePaths)
		for _, path in gonePaths do
			local session = Store.boundSession(path, sessions, bindings)
			if session then
				if session.id == current.id then result.activePath = path end
				row.agent = Agents.urgent(row.agent, activity.sessions[tostring(session.id)])
				local prefix = project.name .. " / "
				local name = tostring(session.name or path)
				table.insert(row.worktrees, {
					path = path, gone = true, session = session,
					label = if string.sub(name, 1, #prefix) == prefix then string.sub(name, #prefix + 1) else name,
					tabs = tabs[tostring(session.id)] or {}, agent = activity.sessions[tostring(session.id)],
				})
			end
		end
		table.insert(rows, row)
	end
	result.groups, result.projects = Groups.split(rows)
	local foldedGroups = Groups.folded()
	for _, group in result.groups do
		group.folded = foldedGroups[group.name] == true
		for _, row in group.projects do group.agent = Agents.urgent(group.agent, row.agent) end
	end
	return result
end

local NAVIGATOR = {
	title = "Projects", about = "Local repositories, Worktrunk worktrees, and dedicated sessions.",
}

-- Overseer also owns PR outline canvases; only navigators show Projects.
local function isNavigator(canvas)
	return canvas.owner == "overseer" and canvas.title == NAVIGATOR.title
end

-- The window's one Projects slot: the navigator canvas. Adopts what a reload
-- (or an older, per-session version) left open and closes any extra, so a
-- window never shows two. Overseer 2's forms took the panel's place; any a
-- restart brought back are closed. A pane can't leave the machine it runs on,
-- so each host you visit has a slot of its own: host id -> pane. This is the
-- shown host's.
local slots = {}
local function slot(cx)
	local host = cx.hosts:current()
	local here = {}
	for _, pane in host.panes do here[pane] = true end
	local kept = slots[host.id]
	if kept and not cx.session:pane(kept) then kept = nil end
	local found = {}
	for _, pane in cx.session:panes() do
		if pane.block == "overseer.form" then cx.layout:close(pane.pane) end
	end
	for _, canvas in cx.canvas:list() do
		if isNavigator(canvas) and here[canvas.pane] and cx.session:pane(canvas.pane) then table.insert(found, canvas.pane) end
	end
	kept = kept or found[1]
	for _, pane in found do
		if pane ~= kept then
			cx.layout:close(pane)
			rendered[pane] = nil
		end
	end
	slots[host.id] = kept
	return kept
end

-- Slow draws trip Tern's budget and pause every timer (see budget.luau), so
-- one that comes close says where its time went, at most once a minute.
local SLOW_DRAW_MS = 35
local slowDrawLogged = -60000
-- Handing the panel to Tern takes most of a big draw. Once that took this long,
-- it gets a callback, so a budget, of its own from then on: the same panel
-- takes 3 to 5 times longer at one moment than at another, so a quick one says
-- nothing about the next. So does a draw whose first half was slow. `showing`
-- is the newest one due.
local HEAVY_SET_MS, SLOW_HALF_MS = 12, 10
local heavy = false
local showing = nil

local function draw(cx)
	local started = tern.now()
	local pane = slot(cx)
	if not pane then return end
	-- A just-opened canvas only accepts updates once canvas:list() reports it.
	local ready = false
	for _, canvas in cx.canvas:list() do
		if canvas.pane == pane then ready = true end
	end
	if not ready then return end
	local modelStart = tern.now()
	local data = model(cx)
	local encodeStart = tern.now()
	local signature = tern.json.encode(data)
	local renderStart = tern.now()
	if rendered[pane] == signature then return end
	local tree = view.render(data)
	local prepared = tern.now()
	-- `callbackStart`: when the callback it runs in began.
	local function show(showCx, callbackStart)
		local setStart = tern.now()
		showCx.canvas:set(pane, { view = tree })
		rendered[pane] = signature
		local finished = tern.now()
		heavy = heavy or finished - setStart >= HEAVY_SET_MS
		local took = math.max(prepared - started, finished - callbackStart)
		if took < SLOW_DRAW_MS or finished - slowDrawLogged < 60000 then return end
		slowDrawLogged = finished
		tern.log.warn(string.format(
			"Overseer: slow draw %.0f ms (slot %.0f, model %.0f, encode %.0f, render %.0f, canvas %.0f; %d bytes)",
			took, modelStart - started, encodeStart - modelStart, renderStart - encodeStart, prepared - renderStart, finished - setStart, #signature))
	end
	showing = nil
	-- A paused timer hook wouldn't run the second half until the pause ends.
	if timerPaused() or not (heavy or prepared - started >= SLOW_HALF_MS) then show(cx, started); return end
	showing = show
	budget.later("show panel", 0, function(nextCx)
		-- A newer draw took its place, or the panel closed.
		if showing ~= show or not nextCx or not nextCx.session:pane(pane) then return end
		showing = nil
		show(nextCx, tern.now())
	end)
end

-- Runs fn(cx) in a timer callback of its own, reporting (not raising) errors.
-- Tern cuts a callback short past its 50 ms budget and pauses that hook (see
-- budget.luau), so hooks other than timers only queue work here, and no
-- single callback carries a whole sequence.
local function separately(label, fn)
	budget.later(label, 0, function(cx)
		if not cx then return end
		local ok, err = pcall(fn, cx)
		if not ok and problem ~= tostring(err) then report(cx, err) end
	end)
end

-- Clicks and commands only queue their work: an overrun in their own hook
-- would pause it and swallow clicks. While the timer hook is paused, though,
-- queued work would wait out the pause, so it runs here instead.
-- So does work marked `now` (see canvas_action).
local function userAction(label, fn, cx, now)
	if not cx or not (now or timerPaused()) then separately(label, fn); return end
	local ok, err = pcall(fn, cx)
	if not ok and problem ~= tostring(err) then report(cx, err) end
end

-- Asks for a draw soon, in a callback of its own; requests made before the
-- draw runs share it. While the timer hook is paused, the first request in a
-- callback draws at once; later ones wait for the queued draw.
local drawQueued = false
local drawnIn = setmetatable({}, { __mode = "k" })
local function redraw(cx)
	if cx and timerPaused() and not drawnIn[cx] then
		drawnIn[cx] = true
		local ok, err = pcall(draw, cx)
		if not ok and problem ~= tostring(err) then report(cx, err) end
	end
	if drawQueued then return end
	drawQueued = true
	budget.later("draw", 0, function(nextCx)
		drawQueued = false
		if not nextCx then return end
		local ok, err = pcall(draw, nextCx)
		if not ok and problem ~= tostring(err) then report(nextCx, err) end
	end)
end

awake.configure(Agents.snapshot, Agents.runsAgent, redraw)

-- Marks `entry[key]` as started now and returns the mark, or nil while a run
-- that isn't lost holds it. Taking over a lost mark goes in the operation log.
local function claim(entry, key, project, what)
	local since = entry[key]
	if since ~= nil and not lost(since) then return nil end
	if since ~= nil then
		oplog.write("warn", { op = "refresh", event = "lost", project = project.name,
			detail = string.format("%s gave no result for %.0f s; started again", what, (tern.now() - since) / 1000) })
	end
	local mark = tern.now()
	entry[key] = mark
	return mark
end

-- Clears `entry[key]` if `mark` still holds it (a lost run's late result doesn't
-- clear the run that took over).
local function release(entry, key, mark)
	if entry[key] == mark then entry[key] = nil end
end

local PR_REFRESH_MS = 120000

-- A refresh step's failures go in the operation log when they start or change,
-- and so does the step working again; repeats of the same error don't.
local function track(project, entry, what, ok, err)
	entry.failing = entry.failing or {}
	local before = entry.failing[what]
	if not ok then
		err = tostring(err or "no result")
		if before and before.err == err then return end
		entry.failing[what] = { err = err, since = if before then before.since else tern.now() }
		oplog.write("warn", { op = "refresh", event = "failed", project = project.name, detail = what .. ": " .. err })
	elseif before then
		entry.failing[what] = nil
		oplog.write("info", { op = "refresh", event = "recovered", project = project.name,
			detail = string.format("%s works again after %.0f s", what, (tern.now() - before.since) / 1000) })
	end
end

-- Pull request badges are best-effort: without gh, GitHub access, or a GitHub
-- origin they simply don't appear. Stale results stay visible until a lookup
-- succeeds again.
local function refreshPullRequests(project, entry)
	local branches, paths = {}, {}
	for _, tree in entry.worktrees do
		if not tree.is_main then
			table.insert(paths, tree.path)
			if tree.branch then table.insert(branches, tree.branch) end
		end
	end
	if #paths == 0 then return end
	table.sort(branches)
	local key = table.concat(branches, "\0")
	if key == entry.prKey and entry.prAt and tern.now() - entry.prAt < PR_REFRESH_MS then return end
	local mark = claim(entry, "prLoading", project, "GitHub PR lookup")
	if not mark then return end
	wt.visited(paths, function(visited, err, cx)
		entry.visited = visited or entry.visited
		track(project, entry, "Earlier branches", visited ~= nil, err)
		if cx then redraw(cx) end
	end)
	wt.pull_requests(project, branches, function(found, err, cx, mine)
		release(entry, "prLoading", mark)
		entry.prAt = tern.now()
		if found then entry.prs, entry.mine, entry.prKey = found, mine, key end
		track(project, entry, "GitHub PR lookup", found ~= nil, err)
		if cx then redraw(cx) end
		if found and cx and not entry.remote then Rails.railsAfterPullRequests(cx, project, entry) end
	end)
end

-- Sub-worktree links (`overseer-parent`), overseer sessions (`overseer-lead`)
-- and whether agent coordination is on, read beside each listing. A failed
-- read keeps the last values, so rows don't jump out of their parents.
local function refreshLinks(project, entry)
	local mark = claim(entry, "linksLoading", project, "Sub-worktree links")
	if not mark then return end
	wt.links(project, function(found, err, cx)
		if found then entry.parents, entry.leads = found.parents, found.leads end
		track(project, entry, "Sub-worktree links", found ~= nil, err)
		-- Coordination works through files on this machine.
		if entry.remote then
			release(entry, "linksLoading", mark)
			if cx then redraw(cx) end
			return
		end
		wt.coordination(project, function(on, switchErr, nextCx)
			release(entry, "linksLoading", mark)
			if on ~= nil then entry.coordination = on end
			track(project, entry, "Agent coordination setting", on ~= nil, switchErr)
			if nextCx then
				redraw(nextCx)
				if on ~= nil then Rails.railsAfterSwitch(nextCx, project, entry) end
				if found then Rails.railsAfterLinks(nextCx, project, entry) end
			end
		end)
	end)
end

-- When the worktrees were made, only for a project sorted by it.
local function refreshCreated(project, entry)
	if project.sort ~= "created" then return end
	local missing = entry.created == nil
	for _, tree in entry.worktrees do missing = missing or (not tree.is_main and entry.created[tree.path] == nil) end
	if not missing then return end
	wt.created(project, function(times, err, cx)
		track(project, entry, "Worktree creation times", times ~= nil, err)
		if times then entry.created = times end
		if cx then redraw(cx) end
	end)
end

local function inferLinear()
	if linearDefault ~= nil then return end
	linearDefault = false
	wt.linear_workspace(function(slug, err, cx)
		if slug then
			linearDefault = slug
			if cx then redraw(cx) end
		else
			tern.log.info("Linear ticket links need a workspace: " .. tostring(err))
		end
	end)
end

-- Worktrees removed outside Overseer (an agent's `wt merge`, `wt remove` in a
-- shell) leave their records behind. After a listing succeeds, a recorded path
-- that is neither listed nor on disk is gone: its display name and Ice Box
-- entry are dropped, and so is its session binding unless that session is
-- still open, in which case the panel flags it (`entry.gone`) for you to close
-- (Gone.sweep closes one with only empty terminals).
-- `worktrees` is Git's whole listing, not only the ones the panel shows.
local function reconcileGone(cx, project, entry, worktrees)
	local listed = {}
	for _, worktree in worktrees do listed[worktree.path] = true end
	local jobs = Store.records("jobs")
	-- What isn't here can't be looked for: its listing alone decides.
	local function gone(path)
		return not listed[path] and not removing(path, jobs) and (Remote.split(path) ~= nil or not tern.fs.exists(path))
	end
	local before = entry.gone or {}
	entry.gone = {}
	local sessions = Store.sessionsById(cx)
	local bindings, unbound = Store.records("sessions"), false
	for path, binding in bindings do
		if binding.project == project.id and gone(path) then
			local open = Store.boundSession(path, sessions, bindings) ~= nil
			local closed = Gone.closed(path, open)
			if open then
				entry.gone[path] = true
				if not before[path] then
					oplog.write("info", { op = "worktree", event = "gone", project = project.name, path = path,
						detail = "removed outside Overseer; its session is still open" })
				end
			elseif closed then
				bindings[path] = nil
				unbound = true
				oplog.write("info", { op = "worktree", event = "gone", project = project.name, path = path,
					detail = "removed outside Overseer; dropped its session record" })
			end
		end
	end
	if unbound then tern.kv.set("sessions", bindings) end
	for _, key in { "worktree-names", "icebox", "folded" } do
		local store = Store.records(key)
		local paths, dropped = store[project.id], false
		for path in (paths or {}) do
			if gone(path) then
				paths[path] = nil
				dropped = true
			end
		end
		if dropped then tern.kv.set(key, store) end
	end
	if project.host then return end
	-- Rails records of gone worktrees (queues drain themselves in flushRails).
	local rails, pruned = Rails.railsState(), false
	for _, key in { "told", "checkin", "unread" } do
		for path in rails[key] do
			if gone(path) then
				rails[key][path], pruned = nil, true
			end
		end
	end
	if pruned then tern.kv.set("rails", rails) end
end

-- Space periodic refreshes by the slowest project's last status scan.
local LISTING_SPACING = 20
local LISTING_SPACING_MAX_MS = 120000
local function listingCost()
	local slowest = 0
	for _, entry in cache do
		-- A remote project has its own pace (Remote.listed).
		if not entry.remote then slowest = math.max(slowest, entry.listMs or 0) end
	end
	return math.min(slowest * LISTING_SPACING, LISTING_SPACING_MAX_MS)
end

-- `done` runs once every worktree listing this call started has finished.
local function refresh(cx, done, periodic)
	lastRefresh = tern.now()
	inferLinear()
	local pending = 0
	local registered = Store.projects()
	for _, project in registered do
		local entry = cache[project.id]
		if not entry then
			entry = { worktrees = {}, since = tern.now(), remote = project.host ~= nil }
			cache[project.id] = entry
		end
		-- Off the network there's nothing to ask, and its rows stay as they are.
		local skip = entry.remote and (not Remote.connected(cx, project) or (periodic and not Remote.due(entry)))
		local mark = not skip and not (periodic and entry.cancelStatusScan) and claim(entry, "loading", project, "Git worktree list")
		if mark then
			pending += 1
			refreshLinks(project, entry)
			local started = tern.now()
			wt.list(project, function(worktrees, err, nextCx)
				release(entry, "loading", mark)
				entry.error = err
				track(project, entry, "Worktree listing", worktrees ~= nil, err)
				if entry.remote then Remote.listed(entry, worktrees ~= nil) end
				if worktrees then
					if entry.cancelStatusScan then entry.cancelStatusScan() end
					local visible = Managed.select(project, registered, worktrees, entry.parents or {})
					local previous, oldByPath = {}, {}
					for _, tree in entry.worktrees do
						previous[tree.path], oldByPath[tree.path] = tree.head, tree
					end
					for _, tree in visible do
						local old = oldByPath[tree.path]
						if old and not tree.prunable and old.head == tree.head and old.branch == tree.branch then
							tree.changes, tree.dirty, tree.conflicts = old.changes, old.dirty, old.conflicts
							tree.status_unknown = old.status_unknown
						end
					end
					entry.worktrees, entry.listed, entry.listedAt = visible, worktrees, tern.now()
					entry.cancelStatusScan = wt.scan_status(visible, function(statusCx)
						entry.cancelStatusScan = nil
						entry.listMs = tern.now() - started
						if statusCx then redraw(statusCx) end
					end)
					if entry.staleSince then
						oplog.write("info", { op = "refresh", event = "fresh", project = project.name,
							detail = string.format("listed again after %.0f s", (tern.now() - entry.staleSince) / 1000) })
						entry.staleSince = nil
					end
					local paths = {}
					for _, tree in (if entry.remote then visible else {}) do table.insert(paths, tree.path) end
					if #paths > 0 then
						wt.programs(paths, function(found, programsErr, programsCx)
							entry.programs = found or entry.programs
							track(project, entry, "Running programs", found ~= nil, programsErr)
							if programsCx then redraw(programsCx) end
						end)
					end
					if nextCx then
						reconcileGone(nextCx, project, entry, worktrees)
						if not entry.remote then Rails.railsAfterListing(nextCx, project, entry, previous) end
					end
				end
				pending -= 1
				if pending == 0 and done and nextCx then done(nextCx) end
				if nextCx then redraw(nextCx) end
				if worktrees then
					refreshPullRequests(project, entry)
					refreshCreated(project, entry)
				end
			end)
		end
	end
	if pending == 0 and done then done(cx) end
	redraw(cx)
end

-- A project without a worktree listing for this long goes in the operation
-- log once, with where its refresh is stuck; its next listing logs `fresh`.
-- An open panel lists every 15 s to 2 min (listingCost), so this is a stall.
local LISTING_STALE_MS = 180000
local function watchListings()
	local now = tern.now()
	for id, entry in cache do
		local last = entry.listedAt or entry.since or now
		if not entry.remote and not entry.staleSince and now - last > LISTING_STALE_MS then
			entry.staleSince = last
			local failing = entry.failing and entry.failing["Worktree listing"]
			local state = if entry.loading then string.format("Git worktree list started %.0f s ago and hasn't answered", (now - entry.loading) / 1000)
				elseif failing then "failing: " .. failing.err
				else string.format("none started; the last refresh began %.0f s ago", (now - lastRefresh) / 1000)
			local project = Store.projectById(id)
			oplog.write("warn", { op = "refresh", event = "stale", project = if project then project.name else id,
				detail = string.format("no worktree listing for %.0f s; %s", (now - last) / 1000, state) })
		end
	end
end

-- ↻ spins from an explicit refresh until its worktree listings finish, and
-- for at least one turn so a fast refresh is still visible.
local SPIN_MIN_MS = 800

local function refreshByHand(cx)
	if spinning ~= nil and not lost(spinning) then return end
	local mark = tern.now()
	spinning = mark
	local started = tern.now()
	-- An explicit refresh also re-checks pull requests immediately.
	for _, entry in cache do entry.prAt = nil end
	if linearDefault == false then linearDefault = nil end
	refresh(cx, function(doneCx)
		local function stop(stopCx)
			if spinning == mark then spinning = nil end
			if stopCx then redraw(stopCx) end
		end
		local left = started + SPIN_MIN_MS - tern.now()
		if left > 0 then budget.later("refresh spinner", left, stop) else stop(doneCx) end
	end)
end

-- Tern panes belong to one tab, so the window's one Projects panel follows you:
-- whenever another tab is shown, it moves there, full height on the left.
local DEFAULT_SHARE = 0.3
-- The width you leave it at travels with it (a share of the tab).
local share = tonumber(tern.kv.get("panel-share")) or DEFAULT_SHARE
-- Whether you want the panel shown; it reopens after vanishing with its tab.
local wantPanel = tern.kv.get("panel-open") == true
-- The tab each host's panel was last placed in (host id -> tab), to tell a
-- closed panel from a closed tab.
local panelTabs = {}

local function firstLeaf(tree, skip)
	if not tree then return nil end
	if tree.pane then return if tree.pane == skip then nil else tree.pane end
	return firstLeaf(tree[1], skip) or firstLeaf(tree[2], skip)
end

-- Whether `tree` contains `pane`.
local function hasPane(tree, pane)
	if not tree then return false end
	if tree.pane then return tree.pane == pane end
	return hasPane(tree[1], pane) or hasPane(tree[2], pane)
end

-- The panel's share of the tab's width while it is the leftmost pane, however
-- deeply the tab's splits nest it. Each "right" split it sits left of multiplies
-- the share; "down" splits don't change its width. A pane that isn't on the left
-- edge returns nil, so pin still moves it there.
local function leftShare(cx, tab, pane)
	local layout = cx.session:layout(tab)
	local node = layout and layout.root
	local share = 1
	while node and not node.pane do
		if node.split == "right" then
			if not hasPane(node[1], pane) then return nil end
			share = share * node.ratio
			node = node[1]
		elseif hasPane(node[1], pane) then
			node = node[1]
		else
			node = node[2]
		end
	end
	if node and node.pane == pane then return share end
	return nil
end

-- Tern resizes in cells, and a hidden tab's cells differ from the shown one's,
-- so steer by the ratio: step, see how far it moved, correct.
local function sizeTo(cx, tab, pane, want)
	local r = leftShare(cx, tab, pane)
	local step = if r then math.floor((want - r) * 180 + 0.5) else 0
	for _ = 1, 8 do
		if not r or math.abs(r - want) < 0.005 or step == 0 then return end
		cx.layout:resize(pane, "right", step)
		local after = leftShare(cx, tab, pane)
		if not after or after == r then return end
		step = math.floor((want - after) * step / (after - r) + 0.5)
		r = after
	end
end

local Companion = require("./companion")
local Blanks = require("./blanks")

-- Moves the slot into `tab`, left of everything, unless it is already there.
-- `fresh`: it was just opened, so the width it has is Tern's, not one you left it at.
local function pin(cx, tab, fresh)
	local pane = slot(cx)
	if not pane then return end
	local layout = cx.session:layout(tab)
	if not layout then return end
	local from = cx.session:tab_of(pane)
	local host = cx.hosts:current().id
	if from == tab and firstLeaf(layout.root) == pane then
		panelTabs[host] = tab
		return
	end
	local target = firstLeaf(layout.root, pane)
	if not target then return end
	if from and not fresh then
		local current = leftShare(cx, from, pane)
		if current and math.abs(current - share) > 0.01 then
			share = math.clamp(current, 0.15, 0.6)
			tern.kv.set("panel-share", share)
		end
	end
	local companion = if from and from ~= tab then Companion.under(cx, from, pane) else nil
	if from ~= tab then
		if from then
			cx.layout:move_to_tab(pane, tab, { focus = false })
		else
			cx.layout:unpark(pane, { focus = false })
		end
	end
	cx.layout:move(pane, target, "left", { focus = false })
	sizeTo(cx, tab, pane, share)
	if companion then Companion.dock(cx, tab, pane, companion) end
	panelTabs[host] = tab
end

local function shownTab(cx)
	local focused = cx.session:focused()
	return focused and cx.session:tab_of(focused)
end

-- Settings (settings.luau) and the New worktree page (host.luau) open in tabs
-- of their own, which the panel leaves alone: each gets the whole tab.
local SETTINGS_BLOCK = "overseer.settings"
local PAGE_BLOCK = "overseer.new-worktree"
local function settingsPane(cx)
	for _, pane in cx.session:panes() do
		if pane.block == SETTINGS_BLOCK then return pane end
	end
	return nil
end

local function pageTab(cx, tab)
	for _, pane in cx.session:panes() do
		if pane.tab == tab and (pane.block == SETTINGS_BLOCK or pane.block == PAGE_BLOCK) then return true end
	end
	return false
end

-- A toast with a button (Tern 0.9.14). Only a toast node drawn in a view can
-- carry one, so it goes through the Projects panel; with the panel hidden, it
-- is a plain toast and `hint` takes the button's place in `sub`. `button` is
-- { label, action, hint? }; its click arrives as an ordinary canvas action.
local noticeCount = 0
local function notify(cx, level, text, sub, button)
	local pane = slot(cx)
	local shown = pane ~= nil and cx.session:tab_of(pane) == shownTab(cx)
	if not button or not shown then
		local hint = button and button.hint
		cx:toast(level, text, if hint then (if sub then sub .. ". " .. hint else hint) else sub)
		return
	end
	noticeCount += 1
	notice = {
		n = noticeCount, at = os.time(), text = text, sub = sub, tone = level,
		action = button.action, label = button.label,
	}
	redraw(cx)
end

-- Forgets finished-agent marks you have now seen (their tab is shown) or that
-- can't be seen any more (their pane closed).
local function markSeen(cx)
	local finished = Agents.finishedAgents()
	if next(finished) == nil then return end
	local tab = shownTab(cx)
	local changed = false
	for key in finished do
		local info = cx.session:pane(tonumber(key))
		if not info or (tab and info.tab == tab) then
			finished[key] = nil
			changed = true
		end
	end
	if changed then tern.kv.set("agents-finished", finished) end
end

local function setWantPanel(want)
	wantPanel = want
	tern.kv.set("panel-open", want)
end

-- You closed the panel or hid it: it goes on every host.
local function hidePanels(cx)
	setWantPanel(false)
	for _, canvas in cx.canvas:list() do
		if isNavigator(canvas) then
			cx.layout:close(canvas.pane)
			rendered[canvas.pane] = nil
		end
	end
	slots, panelTabs = {}, {}
end

-- Opens a fresh navigator in `tab`.
local function openPanel(cx, tab)
	local data = model(cx)
	local pane, err = cx.canvas:open({
		title = NAVIGATOR.title, about = NAVIGATOR.about,
		view = view.render(data), how = "beside", focus = false,
	})
	local host = cx.hosts:current()
	if not pane then
		report(cx, err or "Could not open the Projects panel")
		panelTabs[host.id] = false
		return nil
	end
	slots[host.id] = pane
	rendered[pane] = tern.json.encode(data)
	if tab then pin(cx, tab, true) end
	return pane
end

-- Keeps the panel in the shown tab. Runs on every tab, pane and focus event and
-- each tick, so one disabled hook can't leave it behind.
local function follow(cx, tab)
	local host = cx.hosts:current()
	if host.state ~= "connected" then return end
	tab = tab or shownTab(cx)
	if not tab then return end
	if pageTab(cx, tab) then return end
	local pane = slot(cx)
	local loading, empty = Blanks.check(cx)
	-- Whatever it shows once it fills may be old: draw it again.
	if pane and empty[pane] ~= nil then rendered[pane] = nil end
	-- Ours, or one a restart left in our place: close it and open a new panel.
	local layout = cx.session:layout(tab)
	local lost = pane or (layout and firstLeaf(layout.root))
	if wantPanel and lost and empty[lost] then
		tern.log.warn("Overseer: the Projects panel came back empty; opening it again")
		cx.layout:close(lost)
		rendered[lost] = nil
		slots[host.id], panelTabs[host.id], pane = nil, nil, nil
	end
	if not pane then
		-- One of the canvases still loading may be the panel.
		if loading then return end
		if not wantPanel then return end
		-- Gone while its tab remains: you closed it. Gone with its tab (a closed
		-- session or tab): bring it back here.
		local tabStillOpen = false
		for _, info in cx.session:tabs() do
			if info.id == panelTabs[host.id] then tabStillOpen = true end
		end
		if tabStillOpen then
			hidePanels(cx)
			return
		end
		-- This host refused it; the shortcut asks again.
		if panelTabs[host.id] == false then return end
		openPanel(cx, tab)
		return
	end
	-- Alone in the shown tab: its last terminal just closed. Close the tab as
	-- Tern would have; the tab shown next takes the panel.
	layout = cx.session:tab_of(pane) == tab and cx.session:layout(tab)
	if layout and not firstLeaf(layout.root, pane) then
		cx.layout:park(pane)
		return
	end
	-- A panel already open (for example, from before an update) is one you want.
	if not wantPanel then setWantPanel(true) end
	pin(cx, tab)
end

-- Shows the Projects panel in the shown tab and focuses it, opening it if needed.
local function navigator(cx)
	setWantPanel(true)
	local tab = shownTab(cx)
	local pane = slot(cx)
	if pane then
		if tab then pin(cx, tab) end
	else
		pane = openPanel(cx, tab)
		if not pane then return nil end
	end
	cx.layout:focus(pane)
	refresh(cx)
	return pane
end

-- The Projects shortcut: hides the panel when it has focus, otherwise shows and focuses it.
local function togglePanel(cx)
	local pane = slot(cx)
	if pane and cx.session:focused() == pane then
		hidePanels(cx)
		return
	end
	navigator(cx)
end

local function findWorktree(path)
	for _, project in Store.projects() do
		local entry = cache[project.id]
		for _, worktree in (entry and entry.worktrees or {}) do
			if worktree.path == path then return project, worktree end
		end
	end
	return nil, nil
end

Rails.init({ cache = cache, findWorktree = findWorktree, redraw = redraw, report = report, lost = lost })
Picker.init({ navigator = navigator, notificationLabel = notificationLabel, report = report })
Groups.init({ report = report, redraw = redraw })

-- Shows the worktree's session, creating and binding one when it has none.
-- The panel follows into it (see follow).
local function ensureSession(cx, project, path, branch)
	local session = Store.boundSession(path, Store.sessionsById(cx))
	if session then
		cx.sessions:switch(session.id)
		follow(cx)
		return
	end
	Remote.enter(cx, project, function(nextCx, err)
		if err then report(nextCx, err, "Couldn't open the session"); return end
		local _, dir = Remote.split(path)
		session = nextCx.sessions:create({ name = project.name .. " / " .. (branch or "detached"), cwd = dir })
		local bindings = Store.records("sessions")
		bindings[path] = { id = session.id, host = session.host, project = project.id }
		tern.kv.set("sessions", bindings)
		follow(nextCx)
		redraw(nextCx)
	end)
end

-- Connect on an offline project's header; its worktrees are listed once it's up.
local function connectProject(cx, id)
	local project = Store.projectById(id)
	if not project then report(cx, "Project not found. Refresh Projects."); return end
	Remote.enter(cx, project, function(nextCx, err)
		if err then report(nextCx, err, "Couldn't connect") end
	end)
end

local function openWorktree(cx, path)
	if removing(path) then report(cx, "Check the Delete tab.", "Deletion in progress"); return end
	local project, worktree = findWorktree(path)
	if not project then
		-- A worktree removed outside Overseer: its flagged session can still be shown.
		local session = Store.boundSession(path, Store.sessionsById(cx))
		if session and not tern.fs.exists(path) then
			cx.sessions:switch(session.id)
			follow(cx)
			redraw(cx)
			return
		end
		report(cx, "Worktree not found. Refresh Projects."); return
	end
	if not project.host and not tern.fs.exists(path) then report(cx, "Worktree directory is missing: " .. path, "Worktree unavailable"); refresh(cx); return end
	ensureSession(cx, project, path, worktree.branch)
	redraw(cx)
end

local function token()
	sequence += 1
	return tostring(os.time()) .. "-" .. tostring(math.floor(tern.now() * 1000)) .. "-" .. tostring(math.random(1, 1000000000)) .. "-" .. tostring(sequence)
end

local function closeGuard(cx, path)
	local session = Store.boundSession(path, Store.sessionsById(cx))
	if not session then return nil, nil end
	if session.locked then return nil, "Unlock the session first." end
	return session, nil
end

-- A creation's or deletion's tab opens in the session you were in, which may be
-- another worktree's. Moves those tabs out of a session about to close, so the
-- operations go on. Returns an error when one can't move.
local function moveJobTabs(cx, from, to)
	local tabs = {}
	for _, tab in cx.session:tabs() do tabs[tab.id] = tab end
	for _, job in Store.records("jobs") do
		local tab = tabs[cx.session:tab_of(job.pane)]
		if tab and tab.session == from then
			local moved, err = cx.layout:move_to_new_tab(job.pane, to, { focus = false })
			if not moved then return "Couldn't move the running operation's tab: " .. tostring(err) end
			cx.layout:name_tab(moved, tab.name)
		end
	end
	return nil
end

-- `back`: the session to land in, if it's still there.
local function closeManagedSession(cx, path, expected, back)
	local bindings = Store.records("sessions")
	local binding = bindings[path]
	if not binding then return true end
	if expected and (binding.id ~= expected.id or binding.host ~= expected.host) then return true end
	local session, err = closeGuard(cx, path)
	if err then return false, err end
	if session then
		local shown = cx.sessions:current()
		if shown.id == session.id then
			-- Land in the project's primary checkout session when it's open (it also
			-- holds a deletion's output tab); otherwise any other session.
			local replacement
			local project = Store.projectById(binding.project)
			local primary = project and bindings[project.path]
			for _, other in cx.sessions:list() do
				if back and other.id == back and other.id ~= session.id then replacement = other; break end
				if other.id ~= session.id and other.host == session.host then
					if primary and other.id == primary.id then replacement = other; break end
					replacement = replacement or other
				end
			end
			-- Its host's last one: back to this machine.
			if not replacement and project and project.host then
				for _, other in cx.sessions:list() do
					if other.host ~= session.host then replacement = other; break end
				end
			end
			shown = replacement or cx.sessions:create({ name = "Projects", cwd = project and not project.host and project.path or nil })
			local moveError = moveJobTabs(cx, session.id, shown.id)
			if moveError then return false, moveError end
			if replacement then cx.sessions:switch(replacement.id) end
		else
			local moveError = moveJobTabs(cx, session.id, shown.id)
			if moveError then return false, moveError end
		end
		-- The panel lives in the shown tab: take it into the session shown now,
		-- or it closes with this one.
		follow(cx)
		cx.sessions:close(session.id)
	end
	bindings[path] = nil
	tern.kv.set("sessions", bindings)
	return true
end

Gone.init({ cache = cache, close = closeManagedSession, redraw = redraw })

-- The session shown now and the one before it.
local visits = { now = nil, before = nil }
local function visit(cx)
	local id = cx.sessions:current().id
	if id ~= visits.now then visits.now, visits.before = id, visits.now end
end

-- Work handed off to another machine has a session of one block. Once that is
-- closed Tern would leave you in an empty session, without a tab for the panel,
-- so the session goes too, back to the one you came from.
local function leaveEmptied(cx)
	-- Off the network its blocks are only out of reach.
	if cx.hosts:current().state ~= "connected" then return end
	local current, bindings = cx.sessions:current(), Store.records("sessions")
	local path = nil
	for at, binding in bindings do
		local project = binding.id == current.id and binding.host == current.host and Store.projectById(binding.project)
		if project and project.host then path = at; break end
	end
	if not path then return end
	local tabs, panel = {}, slot(cx)
	for _, tab in cx.session:tabs() do
		if tab.session == current.id then tabs[tab.id] = Companion.under(cx, tab.id, panel) or false end
	end
	for _, pane in cx.session:panes() do
		local below = pane.tab and tabs[pane.tab]
		if below ~= nil and pane.pane ~= panel and not (below and below.pane == pane.pane) then return end
	end
	local ok, err = closeManagedSession(cx, path, nil, visits.before)
	if not ok then report(cx, err, "Session still open"); return end
	redraw(cx)
end

-- Removing a project only stops Overseer tracking it. Display names, Ice Box
-- entries and session bindings are keyed by path, so they stay and come back
-- if the repository is added again.
local function requestProjectRemoval(cx, id)
	local project = Store.projectById(id)
	if not project then report(cx, "Project not found. Refresh Projects."); return end
	for _, job in Store.records("jobs") do
		if job.project == project.id then
			report(cx, "Finish the running worktree operation first.", "Project busy"); return
		end
	end
	confirmation = {
		id = token(), kind = "remove-project", path = project.path, label = project.name, project = project.id,
	}
	redraw(cx)
end

-- Projects removed this run, for the Undo on their toast: id -> { project, index }.
local removedProjects = {}

local function removeProject(cx, request)
	confirmation = nil
	local kept = {}
	for index, project in Store.projects() do
		if project.id == request.project then
			removedProjects[project.id] = { project = project, index = index }
		else
			table.insert(kept, project)
		end
	end
	tern.kv.set("projects", kept)
	cache[request.project], collapsed[request.project] = nil, nil
	notify(cx, "info", "Project removed", notificationLabel(request.label),
		{ label = "Undo", action = "restore-project=" .. request.project })
	redraw(cx)
end

-- Undo on the Project removed toast: puts the project back where it was.
local function restoreProject(cx, id)
	local removed = removedProjects[id]
	removedProjects[id] = nil
	if not removed or Store.projectById(id) then return end
	local all = Store.projects()
	table.insert(all, math.min(removed.index, #all + 1), removed.project)
	tern.kv.set("projects", all)
	cx:toast("info", "Project restored", notificationLabel(removed.project.name))
	refresh(cx)
	redraw(cx)
end

-- Agent coordination, from the project's menu. Turning it on asks first.
local function setCoordination(cx, id, on)
	local project = Store.projectById(id)
	if not project then report(cx, "Project not found. Refresh Projects."); return end
	wt.set_coordination(project, on, function(ok, err, nextCx)
		if not nextCx then return end
		if not ok then report(nextCx, err, "Couldn't change agent coordination"); return end
		local entry = cache[project.id]
		if entry then entry.coordination = on end
		-- A choice made by hand settles the opt-in migration for this repository.
		local migrated = Store.records("coordination-migrated")
		migrated[project.id] = true
		tern.kv.set("coordination-migrated", migrated)
		oplog.write("info", { op = "coordination", event = if on then "on" else "off", project = project.name })
		nextCx:toast("info", if on then "Agent coordination on" else "Agent coordination off", notificationLabel(project.name))
		if on and entry then Rails.railsAfterLinks(nextCx, project, entry) else Rails.flushRails(nextCx) end
		redraw(nextCx)
	end)
end

local function setSort(cx, id, act)
	local all = Store.projects()
	for _, project in all do
		if project.id == id then
			for _, choice in Sort.MODES do
				if choice.id == act then project.sort = choice.mode end
			end
			if cache[id] then refreshCreated(project, cache[id]) end
		end
	end
	tern.kv.set("projects", all)
	redraw(cx)
end

local function requestCoordination(cx, id)
	local project = Store.projectById(id)
	if not project then report(cx, "Project not found. Refresh Projects."); return end
	confirmation = { id = token(), kind = "coordination-on", path = project.path, label = project.name, project = project.id }
	redraw(cx)
end

-- Visualize PR runs and pages by "<project id>#<number>": the progress canvas
-- while it works, then the page's browser pane. Asking again focuses either.
local diagrams = {}

local function setCanvas(cx, pane, md)
	local ok, err = pcall(function() cx.canvas:set(pane, { md = md }) end)
	if not ok then report(cx, err, "Visualize PR failed") end
end

local function fileUrl(path)
	return "file://" .. (string.gsub(path, "[^%w%-%._~/]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function paneOpen(cx, id)
	for _, pane in cx.session:panes() do
		if pane.pane == id then return true end
	end
	return false
end

-- `cx:open` puts a URL in a split beside the focused pane whatever `how` says
-- (a pull request in Tern's own GitHub block, other pages in a browser one),
-- so the new pane moves to a new tab (the panel follows it there). Returns that pane.
local function openInTab(cx, url)
	local before = {}
	for _, pane in cx.session:panes() do before[pane.pane] = true end
	cx:open(url, "tab")
	for _, pane in cx.session:panes() do
		if not before[pane.pane] then
			cx.layout:move_to_new_tab(pane.pane)
			return pane.pane
		end
	end
	return nil
end

-- PR Lens diagrams of the worktree's pull request, on a local page in a tab of
-- its own. Nothing on GitHub or in the checkout changes; see visualize.luau.
local function visualizePr(cx, path)
	local project, worktree = findWorktree(path)
	local entry = project and cache[project.id]
	local pr = entry and entry.prs and worktree.branch and entry.prs[worktree.branch]
	if not pr then report(cx, "No pull request found. Refresh Projects."); return end
	local key = project.id .. "#" .. tostring(pr.number)
	if diagrams[key] and paneOpen(cx, diagrams[key]) then cx.layout:focus(diagrams[key]); return end
	local heading = "# PR #" .. tostring(pr.number) .. " · PR Lens\n\n"
	local pane, err = cx.canvas:open({
		title = "PR #" .. tostring(pr.number) .. " · PR Lens",
		about = "Read-only PR Lens diagrams of pull request #" .. tostring(pr.number) .. " (" .. pr.url
			.. "), drafted by omp from its diff and drawn on this Mac. Nothing on GitHub changes and nothing is published.",
		md = heading .. "Reading the pull request…",
		how = "tab",
	})
	if not pane then report(cx, err or "Could not open a canvas.", "Visualize PR failed"); return end
	diagrams[key] = pane
	local ticket = ticketFor(project, worktree)
	visualize.diagrams(project, worktree, pr.number, ticket and ticket.url, function(text, nextCx)
		if nextCx and nextCx.canvas:get(pane) then
			setCanvas(nextCx, pane, heading .. text .. "\n\nNothing on GitHub changes and nothing is published.")
		end
	end, function(index, failure, nextCx)
		if not nextCx or not nextCx.canvas:get(pane) then return end
		if not index then
			tern.log.warn("Visualize PR #" .. tostring(pr.number) .. " failed: " .. tostring(failure))
			setCanvas(nextCx, pane, heading .. "Couldn't draw the diagrams.\n\n```text\n" .. tostring(failure) .. "\n```")
			return
		end
		-- `cx:open` shows a file:// URL in Tern's editor, so the page goes in a
		-- browser block in the progress canvas's place, which then closes,
		-- leaving the page alone in its tab.
		local ok, call = pcall(function()
			return nextCx.browser:call({ op = "open", owner = pane, url = fileUrl(index), how = "over" })
		end)
		local function unopened(openCx, why)
			setCanvas(openCx, pane, heading .. "The diagrams are drawn, but the page didn't open (" .. tostring(why)
				.. "). It's at `" .. index .. "`.")
		end
		if not ok then unopened(nextCx, call); return end
		call:next(function(result, callErr, openCx)
			openCx = openCx or nextCx
			local block = result and result.ok and result.ok.block
			if not block then
				unopened(openCx, callErr or (result and result.error and result.error.message) or "no browser")
				return
			end
			diagrams[key] = block
			if openCx.canvas:get(pane) then openCx.layout:close(pane) end
		end)
	end)
end

-- A session to keep a removal's output tab in when the worktree being removed
-- is the current session: it closes on success, taking its tabs with it.
-- Prefers the project's primary checkout session, then any other session.
local function outputSession(cx, project, target)
	local sessions = Store.sessionsById(cx)
	local primary = Store.records("sessions")[project.path]
	if primary and primary.id ~= target.id and sessions[tostring(primary.id)] then return primary.id end
	for _, session in cx.sessions:list() do
		if session.id ~= target.id and session.host == target.host then return session.id end
	end
	return nil
end

-- Starts a deletion. Rechecks the worktree, then removes it straight away when
-- it's clean. With uncommitted changes and no `request.force` yet, it shows the
-- changes for you to confirm instead; confirming calls back here with force set.
local jobFinished
local function beginRemoval(cx, request)
	local project = Store.projectById(request.project)
	if not project then
		if confirmation == request then confirmation = nil end
		report(cx, "Project is no longer registered."); redraw(cx); return
	end
	removalChecks[request.path] = request
	redraw(cx)
	local function current(nextCx)
		-- Cancelling or reloading while a check runs never starts a deletion.
		return nextCx ~= nil and removalChecks[request.path] == request
	end
	local function failed(freshCx, text)
		removalChecks[request.path] = nil
		if confirmation == request then confirmation = nil end
		report(freshCx, text, "Worktree deletion failed")
		refresh(freshCx)
	end
	-- On another machine there's no tab: Git runs there over ssh.
	local function launchRemote(nextCx, worktree, force)
		local _, guardError = closeGuard(nextCx, request.path)
		if guardError then failed(nextCx, guardError); return end
		local job = {
			kind = "remove", project = project.id, path = worktree.path, branch = worktree.branch, label = request.label,
			started = os.time(), session = Store.records("sessions")[worktree.path], quiet = request.quiet,
			deleteBranch = Prefs.get().deleteBranches,
		}
		request.running = true
		if confirmation == request then confirmation = nil end
		oplog.write("info", { op = "remove", event = "started", project = project.name, branch = worktree.branch,
			path = worktree.path, detail = if force then "forced" else nil })
		if not request.quiet then nextCx:toast("info", "Deleting worktree", notificationLabel(request.label)) end
		redraw(nextCx)
		wt.remove_remote(project, worktree, force, function(ok, err, doneCx)
			removalChecks[request.path] = nil
			if not doneCx then return end
			job.failure = err
			jobFinished(doneCx, job, if ok then 0 else 1)
			refresh(doneCx)
		end)
	end
	local function launch(nextCx, worktree, force)
		if project.host then launchRemote(nextCx, worktree, force); return end
		local _, guardError = closeGuard(nextCx, request.path)
		-- The helper's tab opens on the shown host.
		if not localHost(nextCx) then guardError = "Switch to the local host, then delete it again." end
		if guardError then failed(nextCx, guardError); return end
		local jobs = Store.records("jobs")
		for _, job in jobs do
			if job.project == project.id and (job.path == worktree.path or (worktree.branch and job.branch == worktree.branch)) then
				failed(nextCx, "A Worktrunk operation is already running for this worktree."); return
			end
		end
		local jobId = token()
		local receipt = tern.plugin.data .. "/removal-" .. jobId .. ".status"
		local deleteBranch = Prefs.get().deleteBranches
		local ready, command = pcall(wt.removal_command, project, worktree, receipt, force, deleteBranch)
		if not ready then failed(nextCx, command); return end
		-- Like creation, the output tab opens in the background; you stay put.
		local terminal = nextCx.layout:new_tab({ cwd = project.path, command = command }, { focus = false })
		if not terminal then failed(nextCx, "Could not open the removal terminal."); return end
		local target = Store.records("sessions")[worktree.path]
		if target and nextCx.sessions:current().id == target.id then
			-- This session closes on success; keep the output somewhere that survives.
			local keep = outputSession(nextCx, project, target)
			if keep then nextCx.layout:move_to_new_tab(terminal, keep, { focus = false }) end
		end
		local tabName = "Delete: " .. request.label
		local tab = nextCx.session:tab_of(terminal)
		if tab then nextCx.layout:name_tab(tab, tabName) end
		jobs[jobId] = {
			kind = "remove", project = project.id, path = worktree.path, branch = worktree.branch,
			label = request.label, receipt = receipt, pane = terminal, started = os.time(),
			session = target, quiet = request.quiet, deleteBranch = deleteBranch,
		}
		tern.kv.set("jobs", jobs)
		watchJob(jobId, jobs[jobId])
		local detail = {}
		if force then table.insert(detail, "forced") end
		if deleteBranch then table.insert(detail, "deletes branch if merged") end
		oplog.write("info", { op = "remove", event = "started", project = project.name, branch = worktree.branch,
			path = worktree.path, detail = if #detail > 0 then table.concat(detail, ", ") else nil })
		removalChecks[request.path] = nil
		if confirmation == request then confirmation = nil end
		if not request.quiet then nextCx:toast("info", "Deleting worktree", notificationLabel(request.label)) end
		redraw(nextCx)
	end
	wt.validate_removal(project, request.worktree, function(worktree, err, nextCx)
		if not current(nextCx) then return end
		if not worktree then failed(nextCx, err); return end
		-- Confirmed for its programs alone, changes made since still stop it.
		if request.force then launch(nextCx, worktree, not request.changes or request.changes.total > 0); return end
		wt.local_changes(worktree.path, function(changes, changesError, changesCx)
			if not current(changesCx) then return end
			if not changes then failed(changesCx, changesError); return end
			local function decide(decideCx, programs)
				-- Clean: the helper, or Git, still refuses if that changes before it runs.
				if changes.total == 0 and #programs == 0 then launch(decideCx, worktree, false); return end
				removalChecks[request.path] = nil
				-- One deleted along with others never loses work: keep it.
				if request.keepIfDirty then
					decideCx:toast("info", "Kept worktree", notificationLabel(request.label)
						.. (if changes.total > 0 then " has uncommitted changes" else " still runs a program"))
					redraw(decideCx)
					return
				end
				request.worktree, request.changes, request.force = table.clone(worktree), changes, true
				request.programs = programs
				confirmation = request
				redraw(decideCx)
			end
			if not project.host then decide(changesCx, {}); return end
			-- Nobody there sees a job started with nohup lose its files.
			wt.programs({ worktree.path }, function(found, programsError, programsCx)
				if not current(programsCx) then return end
				if not found then failed(programsCx, programsError); return end
				decide(programsCx, found[worktree.path] or {})
			end)
		end)
	end)
end

-- Deletes a parent alone, or with its sub-worktrees. Each one goes through its
-- own check, in a callback of its own: clean ones go at once, a dirty
-- sub-worktree is kept, and a dirty parent asks for Force delete as usual.
local function deleteFamily(cx, request, all)
	confirmation = nil
	local project, parent = findWorktree(request.path)
	if not project then report(cx, "Worktree not found. Refresh Projects."); redraw(cx); return end
	if all then
		for _, child in request.children do
			separately("delete " .. child.label, function(nextCx)
				local childProject, worktree = findWorktree(child.path)
				if not childProject or removing(child.path) or removalChecks[child.path] then return end
				beginRemoval(nextCx, {
					id = token(), kind = "delete", path = child.path, label = worktree.branch or child.label,
					project = childProject.id, worktree = table.clone(worktree), force = false, keepIfDirty = true,
				})
			end)
		end
	end
	if removalChecks[request.path] then return end
	beginRemoval(cx, {
		id = token(), kind = "delete", path = request.path, label = request.label,
		project = project.id, worktree = table.clone(parent), force = false,
	})
end

local Cleanup = require("./cleanup")
Cleanup.init({
	confirm = function(request) confirmation = request end, confirming = function() return confirmation end,
	busy = function(path) return removing(path) or removalChecks[path] ~= nil end,
	beginRemoval = beginRemoval, redraw = redraw, report = report, token = token,
})

local function confirmWorktreeAction(cx, id, all)
	local request = confirmation
	if not request or request.id ~= id or request.checking then return end
	if request.kind == "remove-project" then removeProject(cx, request); return end
	if request.kind == "coordination-on" then
		confirmation = nil
		setCoordination(cx, request.project, true)
		redraw(cx)
		return
	end
	local target = request.project and Store.projectById(request.project)
	if not (target and target.host) then goLocal(cx) end
	if request.kind == "delete-family" then deleteFamily(cx, request, all == true); return end
	if request.kind == "cleanup" then Cleanup.start(cx, request); return end
	request.checking = true
	beginRemoval(cx, request)
end

-- Links `branch` under `parent` (nil: top level). The panel moves at once;
-- the links are read back afterwards, so what Worktrunk stored wins.
-- `failure` titles the error report.
local function setParent(cx, project, branch, parent, failure)
	local entry = cache[project.id]
	if entry then
		entry.parents = entry.parents or {}
		entry.parents[branch] = parent
		redraw(cx)
	end
	wt.set_var(project, branch, wt.PARENT_KEY, parent, function(ok, err, nextCx)
		if not ok and nextCx then report(nextCx, err, failure or "Couldn't move the worktree") end
		if entry then refreshLinks(project, entry) end
	end)
end

-- Picks a new parent for a worktree among the top-level ones: a sub-worktree
-- can't own others, and a worktree's own sub-worktrees can't own it.
local function moveUnder(cx, path)
	local project, worktree = findWorktree(path)
	if not project or not worktree.branch then report(cx, "Worktree not found. Refresh Projects."); return end
	if worktree.is_main then report(cx, "The primary checkout can't be a sub-worktree."); return end
	local entry = cache[project.id]
	local ownerOf = Rails.owners(entry)
	local names = Store.records("worktree-names")[project.id] or {}
	local link = entry.parents and entry.parents[worktree.branch]
	local items = {}
	for _, candidate in entry.worktrees do
		if candidate.branch and candidate.path ~= path and not ownerOf[candidate.path] then
			local name = names[candidate.path]
			table.insert(items, {
				label = name or candidate.branch, detail = if name then candidate.branch else nil,
				icon = "branch", current = link == candidate.branch, branch = candidate.branch,
			})
		end
	end
	if #items == 0 then report(cx, "No other worktree can own this one."); return end
	cx:pick({
		items = items, icon = "corner-down-right", action = "move",
		placeholder = "Move " .. (names[path] or worktree.branch) .. " under…",
	}):next(function(item, _err, nextCx)
		if not item or not nextCx or type(item.branch) ~= "string" then return end
		setParent(nextCx, project, worktree.branch, item.branch)
	end)
end

-- Shows the change to what a project lists at once, from Git's last listing;
-- the refresh reads the statuses of what's new.
local function relist(cx, project)
	local entry = cache[project.id]
	if entry and entry.listed then
		entry.worktrees = Managed.select(project, Store.projects(), entry.listed, entry.parents or {})
	end
	refresh(cx)
end

Adopt.init({ cache = cache, findWorktree = findWorktree, relist = relist, refresh = refresh, redraw = redraw })

-- Add existing worktree… on a project's menu: lists one made outside Overseer.
local function addExisting(cx, id)
	local project = Store.projectById(id)
	if not project then report(cx, "Project not found. Refresh Projects."); return end
	wt.list(project, function(trees, err, nextCx)
		if not nextCx then return end
		if not trees then report(nextCx, err, "Couldn't list worktrees"); return end
		local shown = {}
		for _, tree in (cache[id] and cache[id].worktrees or {}) do shown[tree.path] = true end
		local home = if project.host then nil else tern.getenv("HOME")
		local items = {}
		for _, tree in trees do
			if not tree.is_main and not tree.prunable and not shown[tree.path] then
				local under = home and string.sub(tree.path, 1, #home + 1) == home .. "/"
				table.insert(items, {
					label = tree.branch or "Detached HEAD", icon = "branch", path = tree.path,
					detail = if under then "~" .. string.sub(tree.path, #home + 1) else select(2, Remote.split(tree.path)),
				})
			end
		end
		if #items == 0 then
			nextCx:toast("info", "Nothing to add", "Projects lists every worktree of " .. notificationLabel(project.name) .. ".")
			return
		end
		nextCx:pick({
			items = items, icon = "branch", action = "add",
			placeholder = "Add a worktree of " .. project.name .. " to Projects",
		}):next(function(item, _pickErr, pickedCx)
			if not item or not pickedCx or type(item.path) ~= "string" then return end
			Managed.show(project.id, item.path, true)
			relist(pickedCx, project)
		end)
	end)
end

-- Remove from Projects on a worktree's menu: only the panel forgets it. Undo on
-- its toast lists it again: path -> project id, in memory.
local leftOut = {}
local function leaveOut(cx, path)
	local project, worktree = findWorktree(path)
	if not project then report(cx, "Worktree not found. Refresh Projects."); return end
	Managed.show(project.id, path, false)
	leftOut[path] = project.id
	notify(cx, "info", "Removed from Projects", notificationLabel(worktree.branch or "Detached HEAD"),
		{ label = "Undo", action = "show-worktree=" .. path })
	relist(cx, project)
end

local function undoLeaveOut(cx, path)
	local project = leftOut[path] and Store.projectById(leftOut[path])
	leftOut[path] = nil
	if not project then return end
	Managed.show(project.id, path, true)
	relist(cx, project)
end

local function makeTopLevel(cx, path)
	local project, worktree = findWorktree(path)
	if not project or not worktree.branch then report(cx, "Worktree not found. Refresh Projects."); return end
	setParent(cx, project, worktree.branch, nil)
end

local function requestWorktreeAction(cx, kind, path)
	local project, worktree = findWorktree(path)
	local binding = Store.records("sessions")[path]
	-- A worktree removed outside Overseer is no longer listed; only its session can be closed.
	if not project and not (kind == "close" and binding) then report(cx, "Worktree not found. Refresh Projects."); return end
	if removing(path) then report(cx, "This worktree is already being deleted."); return end
	local session, err = closeGuard(cx, path)
	if err then report(cx, err); return end
	local label = if worktree then worktree.branch or "Detached HEAD" else tostring(session and session.name or path)
	if kind == "close" then
		-- Closing a session needs no confirmation: the worktree's files stay.
		if not session then report(cx, "This worktree has no open session."); return end
		local ok, closeError = closeManagedSession(cx, path)
		if not ok then report(cx, closeError, "Session closure failed") else
			cx:toast("info", "Session closed", notificationLabel(label))
		end
		redraw(cx)
		return
	end
	if worktree.is_main or path == project.path then
		report(cx, "The primary checkout cannot be deleted."); return
	end
	if removalChecks[path] then return end
	-- A parent asks whether its sub-worktrees go too.
	local entry = cache[project.id]
	local ownerOf = Rails.owners(entry)
	local names = Store.records("worktree-names")[project.id] or {}
	local family = {}
	for _, other in entry.worktrees do
		if ownerOf[other.path] == path then
			table.insert(family, {
				path = other.path, label = names[other.path] or other.branch or other.path,
				dirty = other.dirty, status_unknown = other.status_unknown,
			})
		end
	end
	if #family > 0 then
		confirmation = {
			id = token(), kind = "delete-family", path = path, label = label, project = project.id, children = family,
		}
		redraw(cx)
		return
	end
	-- Its output opens in a tab here.
	if not project.host then goLocal(cx) end
	beginRemoval(cx, {
		id = token(), kind = "delete", path = path, label = label,
		project = project.id, worktree = table.clone(worktree), force = false,
	})
end

-- The New worktree page (host.luau) in a tab of its own. One at a time: a new
-- one replaces any other. Closing it goes back to the tab it was opened from
-- (in memory: after a reload, Tern picks the tab).
local pageReturn = {}
local function openNewWorktree(cx, project, parent)
	if project.host then report(cx, "Create it there with wt or git worktree, then add it from the project's menu.", "On another machine"); return end
	goLocal(cx)
	if parent and removing(parent.path) then report(cx, "This worktree is being deleted."); return end
	local from = shownTab(cx)
	for _, pane in cx.session:panes() do
		if pane.block == PAGE_BLOCK then
			if pane.tab == from then from = pageReturn[pane.pane] end
			pageReturn[pane.pane] = nil
			cx.layout:close(pane.pane)
		end
	end
	local args = { project.id }
	if parent then
		local names = Store.records("worktree-names")[project.id]
		args = { project.id, parent.path, parent.branch, names and names[parent.path] or parent.branch }
	end
	local pane = cx:new_block(PAGE_BLOCK, args, "tab")
	if not pane then report(cx, "Reload the Overseer plugin.", "Couldn't open New worktree"); return end
	pageReturn[pane] = from
end

local function closePage(cx, pane)
	local tab = cx.session:tab_of(pane)
	local back = pageReturn[pane]
	pageReturn[pane] = nil
	if tab == shownTab(cx) then
		-- Back where you were; after a reload or restart, to another tab.
		if not back or back == tab or not cx.session:layout(back) then
			back = nil
			for _, info in cx.session:tabs() do
				if info.id ~= tab then back = info.id; break end
			end
		end
		local layout = back and cx.session:layout(back)
		local target = layout and firstLeaf(layout.root, slot(cx))
		if target then cx.layout:focus(target) end
	end
	cx.layout:close(pane)
end

-- Shows `err` on the page, which stays open to fix it.
local function pageError(cx, pane, err)
	cx.session:event(pane, { ev = "action", act = "retry", value = tostring(err) })
end

-- Starts Worktrunk's creation of `job.branch` (from the base, or with
-- `job.source` an existing branch or pull request; see wt.creation_command)
-- in a background tab and records `job` for checkJobs. Returns an error
-- message instead when it cannot start.
local function launchCreation(cx, project, job)
	for _, other in Store.records("jobs") do
		if other.project == project.id and other.branch == job.branch then
			return "Creation is already running. Check its setup terminal."
		end
	end
	local id = token()
	local receipt = tern.plugin.data .. "/creation-" .. id .. ".status"
	local ready, command = pcall(wt.creation_command, project, job, receipt)
	if not ready then return command end
	-- A background tab: the panel stays in front while setup runs.
	local terminal = cx.layout:new_tab({ cwd = project.path, command = command }, { focus = false })
	if not terminal then return "Could not open the creation terminal." end
	local tab = cx.session:tab_of(terminal)
	if tab then cx.layout:name_tab(tab, (if job.pr then "Open PR #" .. job.pr .. ": " else "Create: ") .. job.branch) end
	job.kind, job.project, job.receipt, job.pane, job.started = "create", project.id, receipt, terminal, os.time()
	local jobs = Store.records("jobs")
	jobs[id] = job
	tern.kv.set("jobs", jobs)
	watchJob(id, job)
	oplog.write("info", { op = "create", event = "started", project = project.name, branch = job.branch,
		detail = if job.pr then "pull request #" .. job.pr elseif job.track then "tracking " .. job.track
			elseif job.source == "branch" then "existing branch" else nil })
	return nil
end

-- The page checked the branch name, or resolved the existing branch or pull
-- request; this starts the creation. A sub-worktree's parent branch comes from
-- the page, so a refresh still under way after a reload can't lose it.
local function createFromPage(cx, pane, fields)
	local project = Store.projectById(fields.project)
	if not project then pageError(cx, pane, "This project is no longer in Projects."); return end
	if type(fields.branch) ~= "string" or fields.branch == "" then pageError(cx, pane, "Enter a branch name."); return end
	local displayName, nameError = Prefs.displayName(fields.name)
	if nameError then pageError(cx, pane, nameError); return end
	if fields.parent and removing(fields.parent) then pageError(cx, pane, "The parent worktree is being deleted."); return end
	local source = if fields.source == "branch" or fields.source == "pr" then fields.source else nil
	local pr = if source == "pr" then tonumber(fields.pr) else nil
	if source == "pr" and not pr then pageError(cx, pane, "Not a pull request number."); return end
	local launchError = launchCreation(cx, project, {
		branch = fields.branch, displayName = displayName, parent = fields.parent and fields.parentBranch,
		source = source, pr = pr, track = if source == "branch" and fields.track ~= "" then fields.track else nil,
	})
	if launchError then pageError(cx, pane, launchError); return end
	closePage(cx, pane)
	cx:toast("info", "Creating worktree", notificationLabel(displayName or fields.branch))
	redraw(cx)
end

-- Rename: Tern's prompt over the focused pane, starting from the current name.
-- Blank goes back to the branch name.
local function renameWorktree(cx, path)
	local project, worktree = findWorktree(path)
	if not project then report(cx, "Worktree not found. Refresh Projects."); return end
	if removing(path) then report(cx, "This worktree is being deleted."); return end
	local branch = worktree.branch or "Detached HEAD"
	local current = (Store.records("worktree-names")[project.id] or {})[path]
	cx:prompt({
		value = current or "", icon = "pen", action = "rename",
		placeholder = "Display name for " .. branch .. " (blank shows the branch)",
	}):next(function(text, _err, nextCx)
		if text == nil or not nextCx then return end
		local name, nameError = Prefs.displayName(text)
		if nameError then report(nextCx, nameError); return end
		local names = Store.records("worktree-names")
		names[project.id] = names[project.id] or {}
		names[project.id][path] = name
		tern.kv.set("worktree-names", names)
		nextCx:toast("info", if name == nil then "Branch label restored" else "Worktree renamed", notificationLabel(name or branch))
		redraw(nextCx)
	end)
end

-- The worktree's path is only known once Worktrunk has created it, so the
-- display name and parent chosen at creation are attached afterwards, by branch.
local function applyCreated(job)
	local project = Store.projectById(job.project)
	if not project or not (job.displayName or job.parent) then return end
	-- Nested right away, so the row doesn't flash at the top level while the link is saved.
	local entry = cache[project.id]
	if job.parent and entry then
		entry.parents = entry.parents or {}
		entry.parents[job.branch] = job.parent
	end
	wt.list(project, function(trees, _err, cx)
		if not trees or not cx then return end
		for _, tree in trees do
			if tree.branch == job.branch and not tree.is_main then
				if job.parent then setParent(cx, project, job.branch, job.parent, "Couldn't nest the new worktree") end
				local names = Store.records("worktree-names")
				names[project.id] = names[project.id] or {}
				-- A rename made while setup ran wins over the name typed at creation.
				if job.displayName and names[project.id][tree.path] == nil then
					names[project.id][tree.path] = job.displayName
					tern.kv.set("worktree-names", names)
					redraw(cx)
				end
				return
			end
		end
	end)
end

-- A worktree created for a ticket gets an omp agent in its session, already
-- asked to read the ticket. Like the display name, its path is found by branch.
local function startTicketAgent(job)
	local project = Store.projectById(job.project)
	if not job.agentPrompt or not project then return end
	wt.list(project, function(trees, err, cx)
		if not cx then return end
		if not trees then report(cx, err, "Agent not started"); return end
		for _, tree in trees do
			if tree.branch == job.branch and not tree.is_main then
				ensureSession(cx, project, tree.path, tree.branch)
				local ok, startError = pcall(function()
					cx.agents:start({ prompt = job.agentPrompt, cwd = tree.path, command = "omp", how = "tab" })
				end)
				if not ok then report(cx, startError, "Agent not started") end
				redraw(cx)
				return
			end
		end
		report(cx, "No worktree for " .. job.branch .. " after creation.", "Agent not started")
	end)
end

local function decodeQuery(query)
	local fields = {}
	for key, value in string.gmatch(query, "([^&=]+)=([^&]*)") do
		fields[key] = (string.gsub(value, "%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
	end
	return fields
end

-- The New worktree page asks through links (`tern-overseer:create?…`,
-- `tern-overseer:close`): the link hook runs while Tern has paused the timer
-- hook, and userAction then acts in it. Only links opened from the page's own
-- pane count, so one printed in a terminal does nothing.
tern.route.link(function(link, cx)
	local act, query = string.match(link.url, "^tern%-overseer:(%a+)%??(.*)$")
	if not act then return nil end
	local info = cx.session:pane(link.pane)
	if info and info.block == PAGE_BLOCK and (act == "create" or act == "close") then
		local fields = decodeQuery(query)
		userAction("page " .. act, function(nextCx)
			if not nextCx.session:pane(link.pane) then return end
			if act == "create" then createFromPage(nextCx, link.pane, fields) else closePage(nextCx, link.pane) end
		end, cx)
	end
	return { handled = true }
end)

-- The helper's receipt is the only authority on an operation's outcome. A
-- terminal that looks closed or missing is just a hint: Tern can misreport a
-- pane while its program keeps running in the session daemon. Report failure
-- only once the helper process is confirmed gone without writing a receipt.
local function helperFailed(id, job)
	if dead[id] then return true end
	if probing[id] then return false end
	local pidFile = job.receipt .. ".pid"
	if not tern.fs.exists(pidFile) then
		-- Allow the login shell time to start the helper before it writes its PID.
		return os.time() - (job.started or 0) >= 30
	end
	local pid = tonumber(tern.fs.read(pidFile))
	if not pid then return true end
	probing[id] = true
	wt.spawn({ "/bin/kill", "-0", tostring(pid) }, { timeout_ms = 5000 }, function(result)
		probing[id] = nil
		if result and result.status ~= 0 then dead[id] = true end
	end)
	return false
end

-- What a finished job leaves to do: close its tab, update names and sessions,
-- log it, and tell you. Runs in a callback of its own once the job is off the
-- books, so a callback Tern cuts short never repeats or misreports a job.
jobFinished = function(cx, job, status)
	local seconds = math.max(0, os.time() - (job.started or os.time()))
	-- Before the tab closes: a setup that printed warnings goes in the
	-- operation log, with its first warning, and nowhere else.
	-- One on another machine had no tab, and gives its error instead.
	local pane = job.pane and cx.session:pane(job.pane)
	local warnings, detail = {}, job.failure
	if pane then
		warnings, detail = oplog.warnings(oplog.readPane(cx, job.pane, oplog.READ_LINES, true) or {})
	end
	-- On success the output tab has served its purpose: close it (its helper is
	-- only waiting for Enter). Failures keep it open with the error on screen,
	-- including a deletion that reported success but left its directory.
	local succeeded = status == 0 and (job.kind ~= "remove" or not tern.fs.exists(job.path))
	if succeeded and pane then cx.layout:close(job.pane) end
	local project = Store.projectById(job.project)
	oplog.write(if succeeded and #warnings == 0 then "info" else "warn", {
		op = if job.kind == "remove" then "remove" else "create", event = if succeeded then "finished" else "failed",
		project = project and project.name, branch = job.branch, path = job.path, status = status, seconds = seconds,
		warnings = if #warnings > 0 then #warnings else nil, detail = detail,
	})
	if job.kind == "remove" then
		if succeeded and job.deleteBranch and job.branch and project then
			local target = project
			if project.host then
				-- Its base was a guess when it was added; the primary checkout's
				-- branch is what work there starts from.
				target = table.clone(project)
				for _, tree in (cache[project.id] and cache[project.id].listed or {}) do
					if tree.is_main and tree.branch then target.base = tree.branch end
				end
			end
			wt.delete_merged_branch(target, job.branch, function(deleted)
				if not deleted then return end
				oplog.write("info", { op = "remove", event = "branch deleted", project = project.name, branch = job.branch,
					detail = "it's merged" })
			end)
		end
		if succeeded then
			for _, key in { "worktree-names", "icebox", "folded" } do
				local store = Store.records(key)
				if store[job.project] then
					store[job.project][job.path] = nil
					tern.kv.set(key, store)
				end
			end
			local closed, closeError = true, nil
			if job.session then closed, closeError = closeManagedSession(cx, job.path, job.session, if project and project.host then visits.before else nil) end
			if closed then
				if not job.quiet then cx:toast("info", "Worktree deleted", notificationLabel(job.label)) end
			else
				tern.log.warn("Worktree deleted, but its session was left open: " .. tostring(closeError))
				notify(cx, "error", "Worktree deleted", "Session still open",
					{ label = "Close session", action = "close-session=" .. job.path, hint = "Check Tern’s log." })
			end
		else
			-- The setup tab stays open with the error on screen, unless the helper died with it.
			local tab = if pane then { label = "Show", action = "tab=" .. tostring(job.pane), hint = "Check the Delete tab." } else nil
			if job.failure then report(cx, job.failure, "Worktree deletion failed")
			else notify(cx, "error", "Worktree deletion failed", "Session kept", tab) end
		end
	else
		-- Applied on failure too: a partially created worktree keeps its label.
		applyCreated(job)
		if status == 0 then
			if project then wt.prime(project, job.branch) end
			-- A ticket worktree opens on its own, with its agent (startTicketAgent).
			local open = if job.agentPrompt then nil else {
				label = "Open", action = "open-branch=" .. job.branch .. ":" .. job.project,
			}
			notify(cx, "info", "Worktree created", notificationLabel(job.displayName or job.branch), open)
			startTicketAgent(job)
		else
			local tab = if cx.session:pane(job.pane) then { label = "Show", action = "tab=" .. tostring(job.pane), hint = "Check the Create tab for details." } else nil
			notify(cx, "error", "Worktree creation failed", nil, tab)
		end
	end
end

-- Finished jobs wrap up in a callback of their own, or right here while Tern
-- has paused the timer hook (see userAction). Runs from each job's watcher and,
-- as a backstop (a helper that died without a receipt, a watcher that couldn't
-- start), from the tick.
local function checkJobs(cx)
	local jobs = Store.records("jobs")
	local finished = {}
	for id, job in jobs do
		local status
		if tern.fs.exists(job.receipt) then
			status = tonumber(tern.fs.read(job.receipt)) or -1
		else
			local pane = cx.session:pane(job.pane)
			if (not pane or pane.exited ~= nil or pane.error) and helperFailed(id, job) then status = -1 end
		end
		if status ~= nil then finished[id] = { job = job, status = status } end
	end
	if next(finished) == nil then return end
	-- Before the jobs go: a creation the panel never heard of stays hidden.
	Managed.finish(finished)
	-- Off the books before the receipts go: a callback cut short in between
	-- leaves a stray receipt, never a job without one (which reads as failed).
	for id in finished do jobs[id] = nil end
	tern.kv.set("jobs", jobs)
	for id, done in finished do
		probing[id], dead[id] = nil, nil
		local watcher = watchers[id]
		watchers[id] = nil
		if watcher then watcher.child:kill() end
		for _, file in { done.job.receipt, done.job.receipt .. ".pid" } do
			if tern.fs.exists(file) then tern.fs.remove(file) end
		end
		userAction("finish job", function(nextCx) jobFinished(nextCx, done.job, done.status) end, cx)
	end
	refresh(cx)
end

-- Each running job has a watcher: a process that ends once the helper's
-- receipt is in, or the helper is gone without one. Its end arrives in the
-- process hook, so a job finishes when it does even while Tern has paused the
-- timer hook (up to 5 minutes) or runs no timers in an idle window. It gives
-- up after 12 hours; `unload` stops it and the next load starts another.
local WATCH_SCRIPT = [[
i=0
while [ ! -e "$0" ]; do
	[ "$i" -ge 43200 ] && exit 1
	if [ -r "$0.pid" ] && read -r pid 2>/dev/null < "$0.pid" && [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then exit 0; fi
	sleep 1
	i=$((i + 1))
done
]]

watchJob = function(id, job)
	if watchers[id] or type(job.receipt) ~= "string" then return end
	local watcher = {}
	local ok, child = pcall(tern.process.spawn, { "/bin/sh", "-c", WATCH_SCRIPT, job.receipt }, {
		exit = function(result, cx)
			if watchers[id] == watcher then watchers[id] = nil end
			-- Killed (the job finished elsewhere) or gave up: the tick still checks.
			if result.status ~= 0 or not cx then return end
			userAction("job check", checkJobs, cx)
		end,
	})
	if not ok then
		tern.log.warn("Overseer: couldn't watch job " .. tostring(id) .. ": " .. tostring(child))
		return
	end
	watcher.child = child
	watchers[id] = watcher
end

-- Creations' progress, read from their setup tab each tick: the step they're
-- on, and how long their output has been still. A question on the last line
-- (Worktrunk's hook approval prompt) marks one "needs you?" at once; so does
-- CREATE_QUIET_S without output, long enough that a quiet install or code
-- generation step doesn't trip it. Either tells you once. After a reload it
-- just starts over.
local CREATE_QUIET_S = 60

local function trackCreations(cx)
	local jobs = Store.records("jobs")
	local changed = false
	for id, job in jobs do
		if job.kind == "create" and job.pane then
			local state = progress[id] or { changedAt = os.time() }
			progress[id] = state
			local lines = oplog.readPane(cx, job.pane, 15, false)
			if lines then
				local signature = table.concat(lines, "\n")
				if signature ~= state.signature then state.signature, state.changedAt = signature, os.time() end
				local step, asking = oplog.progress(lines)
				local quiet = os.time() - state.changedAt
				local needsYou = asking or quiet >= CREATE_QUIET_S
				-- The row shows elapsed time in 5 s steps: redraw when that, the step
				-- or the flag changes, not on every tick.
				local bucket = (os.time() - (job.started or os.time())) // 5
				if step ~= state.step or needsYou ~= state.needsYou or bucket ~= state.bucket then changed = true end
				state.step, state.asking, state.needsYou, state.bucket = step, asking, needsYou, bucket
				state.quiet = if needsYou and not asking then quiet else nil
				if needsYou and not state.told then
					state.told = true
					local project = Store.projectById(job.project)
					local why = if asking then "It's asking a question in its setup tab"
						else "No output for " .. quiet .. " s. It may be waiting for an answer"
					notify(cx, "error", "Creating " .. (job.displayName or job.branch) .. " may need you", why,
						{ label = "Answer", action = "tab=" .. tostring(job.pane), hint = "Click its row." })
					oplog.write("warn", { op = "create", event = "needs-you", project = project and project.name,
						branch = job.branch, detail = why })
				end
			end
		end
	end
	for id in progress do
		if not jobs[id] then progress[id], changed = nil, true end
	end
	if changed then redraw(cx) end
end

-- The newest operation log entries, as a table over the shown tab (a glimpse:
-- a click outside or Esc puts it away). The full file stays in ops.log.
local LOG_SHOWN = 200
local function showLog(cx)
	local entries = oplog.recent(LOG_SHOWN)
	local pane, err = cx.canvas:open({
		title = "Overseer operation log", view = view.operationLog(entries), how = "glimpse",
		about = "What Overseer did: worktree creations and deletions, briefs, relays and coordination, newest first. Read-only.",
	})
	if not pane then report(cx, err or "Couldn't open the operation log.", "Operation log") end
end

-- Overseer Settings: focuses the Settings tab, or opens one.
local function openSettings(cx)
	goLocal(cx)
	local found = settingsPane(cx)
	if found then cx.layout:focus(found.pane); return end
	if not cx:new_block(SETTINGS_BLOCK, {}, "tab") then report(cx, "Couldn't open Overseer Settings.", "Settings") end
end

-- Commands, like clicks, only queue their work (see userAction).
local function command(id, title, icon, keys, run)
	tern.command({ id = id, title = title, icon = icon, keys = keys, run = function(cx)
		userAction("command " .. id, run, cx)
	end })
end
command("projects", "Show or hide Projects", "branch", { "cmd+alt+shift+p" }, togglePanel)
command("add", "Add project", "folder", nil, Picker.pickProject)
command("create", "Create worktree", "branch", nil, function(cx)
	local project = activeWorktree(cx)
	if project then openNewWorktree(cx, project) else navigator(cx); cx:toast("info", "Choose a project", "Click + beside a project's name.") end
end)
command("ops-log", "Show Overseer's operation log", "list", nil, showLog)
command("settings", "Overseer Settings", "gear", nil, openSettings)
command("toggle-awake", "Toggle keep Mac awake", nil, nil, awake.toggle)

-- Runs `launch` (a shell command and optional cwd) in a new tab of this window
-- named `title`, so you can watch it and answer its questions there.
local function terminalTab(cx, title, launch)
	local terminal = cx.layout:new_tab(launch)
	if not terminal then report(cx, "Couldn't open a terminal for: " .. launch.command, title); return false end
	local tab = cx.session:tab_of(terminal)
	if tab then cx.layout:name_tab(tab, title) end
	return true
end

-- Install or Connect on Settings' Integrations (settings.luau writes kv
-- `setup-request`): runs one of Prefs.SETUP in a new tab of the window it came
-- from, so you can answer the CLI's questions there.
local function runSetup(cx)
	local request = tern.kv.get("setup-request")
	if type(request) ~= "table" then return end
	if request.window and request.window ~= cx:window_key() then return end
	tern.kv.set("setup-request", nil)
	local setup = Prefs.SETUP[request.run]
	if not setup then return end
	if terminalTab(cx, setup.title, { command = setup.command }) then
		oplog.write("info", { op = "setup", event = "started", detail = setup.command })
	end
end

local TICKET_PROMPT = "Please read ticket %s to understand your task and ask any questions you have before we start"

local function projectNames()
	local names = {}
	for _, project in Store.projects() do
		if not project.host then table.insert(names, project.name) end
	end
	if #names == 0 then return "No projects are registered in Overseer." end
	return "Overseer projects: " .. table.concat(names, ", ") .. "."
end

-- A project named (in any case) or given by path; otherwise the current session's.
local function ticketProject(cx, wanted)
	if wanted == nil then
		local project = activeWorktree(cx)
		if project then return project end
		return nil, "The current session isn't an Overseer worktree, so name the project. " .. projectNames()
	end
	if type(wanted) ~= "string" then return nil, "project must be a string." end
	for _, project in Store.projects() do
		if not project.host and (string.lower(project.name) == string.lower(wanted) or project.path == wanted) then return project end
	end
	return nil, "No project named '" .. wanted .. "'. " .. projectNames()
end

tern.carly.export("ticket_worktree", {
	sig = "(ticket: string, project: string?) -> {branch: string, project: string, status: string}",
	doc = "Creates worktree feature/<ticket> (a Linear id such as ENG-123) from the project's base branch. "
		.. "When its setup succeeds, opens the worktree's session and starts omp there, asked to read the ticket "
		.. "and come back with questions. project is a project name or path; omitted, the current session's project. "
		.. "Answers once creation starts; setup runs in a background Create tab. Fails if the branch already exists.",
}, function(ticket, wanted, cx, call)
	if not localHost(cx) then error("Switch to the local host first.", 0) end
	if type(ticket) ~= "string" or not string.match(string.upper(ticket), "^%u[%u%d]*%-%d+$") then
		error("Expected a ticket id such as ENG-123.", 0)
	end
	ticket = string.upper(ticket)
	local project, projectError = ticketProject(cx, wanted)
	if not project then error(projectError, 0) end
	local branch = "feature/" .. ticket
	wt.validate(project, branch, function(ok, err, nextCx)
		-- Cancelling Carly before validation finishes never starts a creation.
		if call.cancelled or not nextCx then return end
		if not ok then call:fail(err); return end
		local launchError = launchCreation(nextCx, project, {
			branch = branch, agentPrompt = string.format(TICKET_PROMPT, ticket),
		})
		if launchError then call:fail(launchError); return end
		nextCx:toast("info", "Creating worktree", notificationLabel(branch))
		redraw(nextCx)
		call:reply({
			branch = branch, project = project.name,
			status = "Setup is running in a background Create tab; omp starts in the worktree's session when it succeeds.",
		})
	end)
	return call:wait(30000)
end)

tern.carly.context(function()
	return "Overseer creates Linear-ticket worktrees with ticket_worktree. " .. projectNames()
end)

-- Ticket and pull request links open in a tab of their own.
local function openLink(cx, url)
	if type(url) ~= "string" or not url:match("^https://") then return end
	openInTab(cx, url)
end

-- The count of a worktree's pull requests: a list of them, to open one.
local function pickPullRequest(cx, path)
	local project, worktree = findWorktree(path)
	local items = if project then Pulls.items(cache[project.id], worktree) else {}
	if #items == 0 then report(cx, "No pull request found. Refresh Projects."); return end
	cx:pick({
		items = items, icon = "merge", action = "open", placeholder = "Open a pull request of this worktree…",
	}):next(function(item, _err, nextCx)
		if item and nextCx then openLink(nextCx, item.url) end
	end)
end

-- Open on the Worktree created toast: the job knew only the branch
-- (`<branch>:<project id>`; a branch name can't hold a colon), so find its path.
local function openBranch(cx, value)
	local branch, id = string.match(value or "", "^([^:]+):(.+)$")
	local project = id and Store.projectById(id)
	if not project then report(cx, "Project not found. Refresh Projects."); return end
	local function openListed(nextCx)
		for _, tree in (cache[project.id] and cache[project.id].worktrees or {}) do
			if tree.branch == branch then openWorktree(nextCx, tree.path); return true end
		end
		return false
	end
	if openListed(cx) then return end
	refresh(cx, function(nextCx)
		if not openListed(nextCx) then report(nextCx, "No worktree for " .. branch .. ".", "Worktree not opened") end
	end)
end

-- What opens a terminal or a page on this machine, also from a session on another.
local LOCAL_ACTIONS = { cleanup = true, visualize = true }

local function canvasAction(ev, cx)
	if ev.act == "settings" then
		openSettings(cx)
		return
	elseif ev.act == "link" then
		openLink(cx, ev.value)
		return
	elseif ev.act == "pull-requests" then
		pickPullRequest(cx, ev.value)
		return
	elseif ev.act == "toggle-awake" then
		awake.toggle(cx)
		return
	elseif ev.act == "awake-on" then
		awake.setMode(cx, "on")
		return
	elseif ev.act == "awake-auto" then
		awake.setMode(cx, "auto")
		return
	elseif ev.act == "awake-off" then
		awake.setMode(cx, "off")
		return
	end
	if LOCAL_ACTIONS[ev.act] then goLocal(cx) end
	if ev.act == "add" then Picker.pickProject(cx)
	elseif ev.act == "connect" then connectProject(cx, ev.value)
	elseif ev.act == "refresh" then
		refreshByHand(cx)
	elseif ev.act == "collapse" then collapsed[ev.value] = not collapsed[ev.value]; redraw(cx)
	elseif ev.act == "fold" then
		local project = findWorktree(ev.value)
		if not project then report(cx, "Worktree not found. Refresh Projects."); return end
		local folded = Store.records("folded")
		folded[project.id] = folded[project.id] or {}
		folded[project.id][ev.value] = if folded[project.id][ev.value] then nil else true
		tern.kv.set("folded", folded)
		redraw(cx)
	elseif ev.act == "add-worktree" then
		-- From a project's menu, or the button of an empty project (`value` is its id).
		addExisting(cx, view.projectId(ev.node) or ev.value)
	elseif ev.act == "cleanup" then Cleanup.open(cx, view.projectId(ev.node))
	elseif ev.act == "cleanup-pick" then Cleanup.pick(cx, ev.value)
	elseif ev.act == "cleanup-folder" then Cleanup.pickFolder(cx, ev.value)
	elseif ev.act == "remove-worktree" then leaveOut(cx, view.worktreePath(ev.node))
	elseif ev.act == "show-worktree" then undoLeaveOut(cx, ev.value)
	elseif ev.act == "move-under" then moveUnder(cx, view.worktreePath(ev.node))
	elseif ev.act == "make-top-level" then makeTopLevel(cx, view.worktreePath(ev.node))
	elseif ev.act == "create" then
		local project = Store.projectById(ev.value)
		if project then openNewWorktree(cx, project) end
	elseif ev.act == "open-worktree" then openWorktree(cx, ev.value)
	elseif ev.act == "icebox-add" or ev.act == "icebox-remove" then
		local project, worktree = findWorktree(view.worktreePath(ev.node))
		if not project then report(cx, "Worktree not found. Refresh Projects."); return end
		local icebox = Store.records("icebox")
		icebox[project.id] = icebox[project.id] or {}
		icebox[project.id][worktree.path] = if ev.act == "icebox-add" then true else nil
		tern.kv.set("icebox", icebox)
		redraw(cx)
	elseif ev.act == "toggle-icebox" then
		tern.kv.set("show-icebox", tern.kv.get("show-icebox") == false)
		redraw(cx)
	elseif string.sub(ev.act, 1, 5) == "sort-" then setSort(cx, view.projectId(ev.node), ev.act)
	elseif ev.act == "move-project" then
		local id, to = view.movedProject(ev.item), tonumber(ev.value)
		if id and to and Groups.place(id, view.groupName(ev.node), to) then redraw(cx) end
	elseif ev.act == "drop-project" then
		local id, other = view.movedProject(ev.item), view.movedProject(ev.node)
		if id and other and Groups.beside(id, other, ev.value == "after") then redraw(cx) end
	elseif ev.act == "drop-group" then
		-- On the header, so first in the group.
		local id, name = view.movedProject(ev.item), view.groupName(ev.node)
		if id and name and Groups.place(id, name, 0) then redraw(cx) end
	elseif ev.act == "drop-loose" then
		-- Below them all: last of the projects in no group.
		local id = view.movedProject(ev.item)
		if id and Groups.place(id, nil) then redraw(cx) end
	elseif ev.act == "move-group" then
		local name, to = view.groupName(ev.item), tonumber(ev.value)
		if name and to and Groups.move(name, to) then redraw(cx) end
	elseif ev.act == "fold-group" then
		Groups.toggle(view.groupName(ev.value))
		redraw(cx)
	elseif ev.act == "choose-group" then Groups.choose(cx, view.projectId(ev.node))
	elseif ev.act == "rename-group" then Groups.askName(cx, view.groupName(ev.node))
	elseif ev.act == "ungroup" then
		Groups.ungroup(view.groupName(ev.node))
		redraw(cx)
	elseif ev.act == "remove-project" then
		requestProjectRemoval(cx, view.projectId(ev.node))
	elseif ev.act == "coordination-on" then
		requestCoordination(cx, view.projectId(ev.node))
	elseif ev.act == "coordination-off" then
		setCoordination(cx, view.projectId(ev.node), false)
	elseif ev.act == "visualize" then
		visualizePr(cx, view.worktreePath(ev.node))
	elseif ev.act == "make-lead" then
		local path, pane = view.tabTarget(ev.node)
		if path then Rails.makeLead(cx, path, pane) else report(cx, "Pane not found. Refresh Projects.") end
	elseif ev.act == "create-child" then
		local project, worktree = findWorktree(view.worktreePath(ev.node))
		if project then openNewWorktree(cx, project, worktree)
		else report(cx, "Worktree not found. Refresh Projects.") end
	elseif ev.act == "rename" then
		renameWorktree(cx, view.worktreePath(ev.node))
	elseif ev.act == "close-session" then
		-- From a row's menu, or the Close session button on a toast (`value` is the path).
		requestWorktreeAction(cx, "close", view.worktreePath(ev.node) or ev.value)
	elseif ev.act == "open-branch" then openBranch(cx, ev.value)
	elseif ev.act == "restore-project" then restoreProject(cx, ev.value)
	elseif ev.act == "delete-worktree" then
		requestWorktreeAction(cx, "delete", view.worktreePath(ev.node))
	elseif ev.act == "confirm" then confirmWorktreeAction(cx, ev.value)
	elseif ev.act == "confirm-all" then confirmWorktreeAction(cx, ev.value, true)
	elseif ev.act == "cancel" then
		if confirmation and confirmation.id == ev.value then
			if removalChecks[confirmation.path] == confirmation then removalChecks[confirmation.path] = nil end
			confirmation = nil
			redraw(cx)
		end
	elseif ev.act == "tab" then
		local pane = tonumber(ev.value)
		if pane and cx.session:pane(pane) then
			cx.layout:focus(pane)
			follow(cx)
		end
	end
end

local CANVAS_ACTIONS = {}
for _, act in {
	"settings", "add", "refresh", "collapse", "create", "open-worktree", "link", "icebox-add", "icebox-remove",
	"toggle-icebox", "remove-project", "visualize", "rename", "add-worktree", "remove-worktree", "show-worktree",
	"cleanup", "cleanup-pick", "cleanup-folder", "pull-requests",
	"close-session", "delete-worktree", "confirm", "confirm-all", "cancel", "tab", "fold", "move-under", "make-top-level",
	"make-lead", "create-child", "coordination-on", "coordination-off", "open-branch", "restore-project",
	"toggle-awake", "awake-on", "awake-auto", "awake-off", "connect",
	"sort-name", "sort-created", "sort-recent", "move-project",
	"drop-project", "drop-group", "drop-loose", "move-group", "fold-group", "choose-group", "rename-group", "ungroup",
} do CANVAS_ACTIONS[act] = true end

-- Clicks only queue their work (see userAction): an overrun here would pause
-- the hook and swallow clicks until the pause ends. Showing a session or pane
-- that is already open is the exception: a 0 ms timer fires up to 250 ms late
-- in a busy window (measured on Tern 1.0.2), and the switch itself takes a few
-- ms, with its draw still queued.
tern.on("canvas_action", function(ev, cx)
	if not CANVAS_ACTIONS[ev.act] then return false end
	local now = ev.act == "tab" or (ev.act == "open-worktree" and Store.boundSession(ev.value, Store.sessionsById(cx)) ~= nil)
	userAction("click " .. ev.act, function(nextCx) canvasAction(ev, nextCx) end, cx, now)
	return true
end)

-- ⌘T in a worktree's session opens the tab in the worktree, running what a
-- built-in new tab runs: the agent command when Settings › New tabs and splits
-- open is Agent, else the login shell.
tern.override("new_tab", function(cx)
	if not localHost(cx) then return false end
	local _, worktree = activeWorktree(cx)
	if not worktree then return false end
	local launch: { cwd: string, command: string? } = { cwd = worktree.path }
	if string.lower(tostring(cx.settings:get("new_blocks"))) == "agent" then
		launch.command = cx.settings:get("agent_command")
	end
	cx.layout:new_tab(launch)
	return true
end)

tern.chrome.status(function()
	return { { text = "Projects", icon = "branch", command = "plugin.overseer.projects" } }
end)

-- Moves the panel into the shown tab and draws it, in a callback of its own;
-- changes made before it runs share it. `quiet` skips the draw: the tick
-- follows every 750 ms but only needs to draw for its clocks (elapsed times,
-- "checked in"), and a draw every tick kept Overseer near Tern's budget, so
-- a busy machine tripped it and paused every timer.
local followQueued, followDraws = false, false
local TICK_DRAW_MS = 5000
local lastTickDraw = -TICK_DRAW_MS
local function followNow(cx, drawIt)
	visit(cx)
	local ok, err = pcall(follow, cx)
	if not ok then tern.log.warn("Projects panel: " .. tostring(err)) end
	ok, err = pcall(markSeen, cx)
	if not ok then tern.log.warn("Overseer: agent marks: " .. tostring(err)) end
	if drawIt then redraw(cx) end
end
local function followSoon(quiet)
	followDraws = followDraws or not quiet
	if followQueued then return end
	followQueued = true
	budget.later("follow", 0, function(cx)
		followQueued = false
		local drawIt = followDraws
		followDraws = false
		if cx then followNow(cx, drawIt) end
	end)
end
-- From an event: soon, or while Tern has paused the timer hook, at once (like
-- userAction), so the panel doesn't wait out the pause in the tab you left.
local function followFrom(cx)
	if cx and timerPaused() then followNow(cx, true) else followSoon() end
end

-- Each piece of a tick runs in a callback of its own. The next tick is
-- queued first, so an error can't stop the ticks. What can't wait for a tick
-- (jobs finishing, the panel following you) has its own triggers (watchJob,
-- followFrom).
local TICK_MS = 750
-- A gap this long between ticks, beyond the time the Mac slept, goes in the
-- operation log when the tick runs again (`tick late`): the wake process
-- should keep gaps to a few seconds outside timer pauses. Wall-clock seconds;
-- the Mac's last sleep comes from `sysctl kern.sleeptime kern.waketime`, so a
-- sleep (overnight: one every 15 minutes or so, between dark wakes) isn't
-- reported as a stall.
local TICK_GAP_S = 60
local lastTickAt = os.time()
local tick
local settingsRev = tern.kv.get("settings-rev")
local hostsUp = nil

local function scheduleTick()
	budget.later("tick", TICK_MS, tick)
end

local function reportGap(from, to, paused)
	wt.spawn({ "/usr/sbin/sysctl", "-n", "kern.sleeptime", "kern.waketime" }, { timeout_ms = 5000 }, function(result)
		local slept = 0
		local output = if result and result.status == 0 then result.stdout else ""
		-- Each line is `{ sec = N, usec = N } <date>`: sleep first, then wake.
		local sleptAt, wokeAt = string.match(output, "{ sec = (%d+).-{ sec = (%d+)")
		sleptAt, wokeAt = tonumber(sleptAt), tonumber(wokeAt)
		if sleptAt and wokeAt and sleptAt >= from and wokeAt <= to and wokeAt > sleptAt then slept = wokeAt - sleptAt end
		if to - from - slept < TICK_GAP_S then return end
		local notes = {}
		if slept > 0 then table.insert(notes, string.format("the Mac slept %d s of it", slept)) end
		if paused then table.insert(notes, "Tern paused the timer hook in between") end
		oplog.write("warn", { op = "tick", event = "late", detail = string.format("no tick for %d s%s", to - from,
			if #notes > 0 then "; " .. table.concat(notes, "; ") else "") })
	end)
end

tick = function(cx)
	scheduleTick()
	local now = os.time()
	local from = lastTickAt
	lastTickAt = now
	if now - from >= TICK_GAP_S then
		-- A pause that ended within the gap explains up to 5 minutes of it.
		reportGap(from, now, tern.now() - (pausedUntil.timer or -math.huge) < (now - from) * 1000)
	end
	separately("awake", awake.syncWindow)
	if not cx then return end
	local here = localHost(cx)
	watchListings()
	-- A machine came or went: its projects say so, and one that came is listed.
	local up = Remote.signature(cx)
	if up ~= hostsUp then
		hostsUp = up
		for _, entry in cache do
			if entry.remote then entry.nextAt = nil end
		end
		separately("hosts changed", refresh)
	end
	-- Settings changed (settings.luau bumps the rev): read Git config and the
	-- listings again, and draw.
	local rev = tern.kv.get("settings-rev")
	if rev ~= settingsRev then
		settingsRev = rev
		separately("settings changed", function(nextCx)
			refresh(nextCx)
			redraw(nextCx)
		end)
	end
	-- These open tabs on the shown host, so they wait for this one.
	if here and tern.kv.get("setup-request") ~= nil then separately("setup", runSetup) end
	separately("job check", checkJobs)
	if here and Cleanup.running() then separately("clean up", Cleanup.pump) end
	separately("creation progress", trackCreations)
	-- In case an agent_state event was missed (see listAgents).
	if Agents.due() then
		separately("agents", function(nextCx)
			Agents.listAgents(nextCx, nextCx.session:panes())
			Ended.backfill(Agents.sessionFiles(), wt.spawn, redraw)
			redraw(nextCx)
		end)
	end
	-- Other windows judge this one's leads and briefs by what it last published.
	if windows.due() then
		separately("agents share", function(nextCx) if nextCx then windows.publish(nextCx, Rails.worktreeAgents(nextCx)) end end)
	end
	-- A hidden panel refreshes more slowly. Slow status scans space refreshes further apart.
	local interval = math.max(if #cx.canvas:list() > 0 then 15000 else 60000, listingCost())
	if tern.now() - lastRefresh >= interval then
		lastRefresh = tern.now()
		separately("refresh", function(nextCx) refresh(nextCx, nil, true) end)
	end
	separately("mail", Rails.deliverMail)
	separately("rails", Rails.flushRails)
	-- Events draw at once; the tick only for its clocks, every few seconds.
	local clocks = tern.now() - lastTickDraw >= TICK_DRAW_MS
	if clocks then
		lastTickDraw = tern.now()
		if up ~= "" then separately("remote sessions", Adopt.sync) end
		separately("gone sessions", Gone.sweep)
	end
	followSoon(not clocks)
end

-- Tern runs a window's plugin timers only when something wakes the window,
-- such as a plugin event or a process's output. The end of a timer pause
-- doesn't (measured on Tern 0.9.28: a 1 s timer chain stood still for a
-- minute after a 5 s pause, and an idle window ran it only at each wake), and
-- typing in a terminal seems not to: 2.6.3's development build, without this,
-- left the panel's listings stale for an hour.
-- A process printing a line every WAKE_S wakes it; its callback does nothing,
-- so it can't trip the process hook. It ends itself after WAKE_LINES lines and
-- is started again, so a copy a failed reload left behind doesn't run on.
local WAKE_S, WAKE_LINES = 5, 720
local wake = nil
local unloading = false

local function startWake()
	local started = tern.now()
	local script = string.format('i=0; while [ "$i" -lt %d ]; do sleep %d; echo; i=$((i + 1)); done', WAKE_LINES, WAKE_S)
	local ok, child = pcall(tern.process.spawn, { "/bin/sh", "-c", script }, {
		stdout = function() end,
		exit = function(result)
			wake = nil
			if unloading then return end
			-- One that dies at once would only die again.
			if tern.now() - started < WAKE_S * 1000 then
				tern.log.warn("Overseer: the wake process stopped (status " .. tostring(result.status) .. ")")
				return
			end
			startWake()
		end,
	})
	if ok then wake = child else tern.log.warn("Overseer: the wake process could not start: " .. tostring(child)) end
end

-- The wake process and the job watchers end with this VM; the next load
-- starts new ones.
tern.on("unload", function()
	unloading = true
	if wake then wake:kill() end
	for _, watcher in watchers do watcher.child:kill() end
	awake.stop()
end)

tern.on("window_start", function(_cx)
	separately("refresh", refresh)
	followSoon()
end)
-- Every tab, pane and focus change moves the panel into the shown tab. A
-- session ended by another window or `tern kill session` fires no
-- pane_closed here, only session_ended.
for _, name in { "focus", "tab_created", "tab_closed", "pane_created", "pane_closed", "session_ended" } do
	tern.on(name, function(_ev, cx)
		-- Before the panel is moved out of the tab.
		if name == "pane_closed" then separately("closed block", leaveEmptied) end
		followFrom(cx)
	end)
end
-- An agent starting again clears its finished mark; any change redraws. The
-- rails record and relay the change, and an agent appearing or leaving can
-- change a worktree's overseer session.
tern.on("agent_state", function(ev, _cx)
	Agents.setState(ev.pane, ev.new)
	if ev.new == "working" or ev.new == "waiting_input" then
		separately("agent state", function() Agents.setFinished(ev.pane, nil) end)
		separately("rails agent", function(cx)
			if cx then Rails.onAgentChange(cx, ev.pane, if ev.new == "working" then "working" else "waiting") end
		end)
	end
	-- agent_finished leaves out a turn that ends while a prompt waits.
	if (ev.old == "working" or ev.old == "waiting_input") and (ev.new == "idle" or ev.new == "exited") then
		separately("agent ended", function(cx) if cx then Ended.finished(cx, ev.pane) end end)
	end
	if ev.old == nil or ev.new == "exited" then
		separately("rails leads", function(cx) if cx then Rails.syncAllLeads(cx) end end)
	end
	if ev.new == "working" or ev.old == "working" then
		separately("awake", awake.syncWindow)
	end
	followSoon()
end)
-- A turn that ends out of sight leaves a done or failed mark until you look.
tern.on("agent_finished", function(ev, _cx)
	if ev.result == "done" or ev.result == "failed" then
		separately("agent ended", function(cx) if cx then Ended.finished(cx, ev.pane) end end)
		separately("agent finished", function(cx)
			local info = cx.session:pane(ev.pane)
			if info and info.tab ~= shownTab(cx) then Agents.setFinished(ev.pane, ev.result) end
		end)
		separately("rails agent", function(cx)
			if cx then Rails.onAgentChange(cx, ev.pane, ev.result) end
		end)
	else
		separately("rails leads", function(cx) if cx then Rails.syncAllLeads(cx) end end)
	end
	followSoon()
end)
-- Tern pauses a hook whose callback ran over its budget; due timers and
-- process results wait for the pause, so catching up is one follow and draw.
tern.on("budget", function(ev, _cx)
	tern.log.warn(budget.describe(ev))
	pausedUntil[ev.hook] = if ev.state == "paused" then tern.now() + (ev.paused_ms or 0) + 1000 else tern.now()
	if ev.state == "resumed" then followSoon() end
end)
-- Timers are restarted on reload; window_start intentionally is not.
scheduleTick()
startWake()
separately("awake", awake.syncWindow)
for id, job in Store.records("jobs") do watchJob(id, job) end
-- Every load, so a fresh install or an upgrade to a new plugin dir links omp to this copy.
budget.later("omp link", 0, function() omplink.ensure() end)
-- 2.1's self-reload cooldown; nothing reads it any more.
tern.kv.set("self-reload", nil)
-- Overseer 2 kept each open form's request and answer in kv; nothing reads them now.
budget.later("forget forms", 0, function()
	local read, raw = pcall(tern.fs.read, tern.plugin.data .. "/kv.json", 4194304)
	local decoded, all = pcall(tern.json.decode, if read then raw else "")
	if not decoded or type(all) ~= "table" then return end
	for key in all do
		if string.find(key, "^pending%-form:") or string.find(key, "^form:") then tern.kv.set(key, nil) end
	end
end)
