--!nonstrict
-- Families of worktrees and the agents in them: which worktree is whose
-- sub-worktree, the messages Overseer relays between their sessions
-- (coordination), and the briefs that start a sub-worktree's session.
local wt = require("./worktrunk")
local budget = require("./budget")
local oplog = require("./oplog")
local windows = require("./windows")
local Store = require("./store")
local Agents = require("./agents")
local Lineage = require("./lineage")

-- The window's: the per-project cache, and functions that need its panel.
local cache, findWorktree, redraw, report, lost
local function init(window)
	cache, findWorktree, redraw = window.cache, window.findWorktree, window.redraw
	report, lost = window.report, window.lost
end

-- Sub-worktrees. A branch's `overseer-parent` link (entry.parents) names a
-- branch; a worktree's owner is the top of that chain among the project's
-- listed worktrees, so nesting is one level deep. A link to a branch without
-- a listed worktree, a primary checkout as the child, or a cycle leaves the
-- worktree on top. `pending` adds links of creations still under way
-- (branch -> parent branch). Returns path -> owner path.
local function owners(entry, pending)
	local result = {}
	if not entry or not entry.worktrees then return result end
	local parents = entry.parents or {}
	if pending then
		parents = table.clone(parents)
		for branch, parent in pending do
			if parents[branch] == nil then parents[branch] = parent end
		end
	end
	local byBranch = {}
	for _, worktree in entry.worktrees do
		if worktree.branch then byBranch[worktree.branch] = worktree end
	end
	for _, worktree in entry.worktrees do
		if worktree.branch and not worktree.is_main then
			local owner, branch, seen = nil, parents[worktree.branch], { [worktree.branch] = true }
			while branch do
				if seen[branch] then owner = nil; break end
				local parent = byBranch[branch]
				if not parent then break end
				owner = parent
				if parent.is_main then break end
				seen[branch] = true
				branch = parents[branch]
			end
			if owner then result[worktree.path] = owner.path end
		end
	end
	return result
end

-- Coordination rails (opt-in per repository; see wt.coordination). Overseer
-- tells a worktree's overseer session (an agent in one of its tabs) what
-- happens in its family of sub-worktrees, handing it over with cx.agents:ask.
-- Kept in kv "rails", keyed by worktree path unless noted; times are os.time()
-- seconds, so they survive restarts:
--   queue    messages waiting for the worktree's overseer session or the rate limit
--   unread   messages delivered since you last looked at the worktree's session
--   sentAt   per pane id: when that session last got a message
--   checkin  when an agent turn last ended in the worktree
--   told     what its parent was already told: waiting, failed, pr ("number@head")
local function railsState()
	local state = Store.records("rails")
	for _, key in { "queue", "unread", "sentAt", "checkin", "told" } do
		if type(state[key]) ~= "table" then state[key] = {} end
	end
	return state
end

-- macOS reaches /tmp, /var and /etc through /private; Worktrunk reports the
-- resolved path and agents may report either, so both compare without it.
local function comparable(path)
	local rest = string.match(path, "^/private(/[^/]+)")
	if rest == "/tmp" or rest == "/var" or rest == "/etc" then return string.sub(path, 9) end
	return path
end

-- This window's running agent blocks per listed worktree path, matched by
-- working directory (the deepest worktree containing it).
local function worktreeAgents(cx)
	local paths = {}
	for _, entry in cache do
		for _, worktree in (entry.worktrees or {}) do table.insert(paths, worktree.path) end
	end
	local byPath = {}
	for _, agent in Agents.snapshot(cx).agents do
		if agent.state ~= "exited" and type(agent.cwd) == "string" then
			local best, cwd = nil, comparable(agent.cwd)
			for _, path in paths do
				local root = comparable(path)
				if (cwd == root or string.sub(cwd, 1, #root + 1) == root .. "/") and (not best or #path > #best) then
					best = path
				end
			end
			if best then
				byPath[best] = byPath[best] or {}
				table.insert(byPath[best], agent)
			end
		end
	end
	return byPath
end

local function paneKey(pane)
	return string.format("%d", pane)
end

-- The pane of a worktree's overseer session, in this window: its
-- `overseer-lead` while that agent runs here, else the worktree's only running
-- agent in any window when that one is here, else nil (so also nil while the
-- lead runs in another window, which delivers its messages).
local function leadOf(entry, worktree, agents, others)
	local live = agents[worktree.path] or {}
	local lead = worktree.branch and entry and entry.leads and entry.leads[worktree.branch]
	for _, agent in live do
		if paneKey(agent.pane) == lead then return agent.pane end
	end
	if lead and others.panes[lead] then return nil end
	return if #live == 1 and (others.count[worktree.path] or 0) == 0 then live[1].pane else nil
end

-- Coordination rails, the relays: what happens in a sub-worktree's session
-- reaches its parent's overseer session, and a parent branch moving reaches
-- the sub-worktrees built on it. Decisions come from Tern's agent states and
-- git, never from what an agent wrote; quoted text is only passed along.

-- A session gets at most one message a minute; what comes sooner waits in its
-- queue and goes out together. Messages you send from Projects skip the wait.
local RAILS_RATE_S = 60
local RAILS_QUEUE_MAX = 8
local RAILS_ATTEMPTS = 3
-- A finished turn is relayed once its pull request is known, if that's within this long.
local RAILS_PR_WAIT_S = 15 * 60

local function oneLine(text, limit)
	local flat = string.gsub(string.gsub(text or "", "%s+", " "), "^ ", "")
	local cut = utf8.offset(flat, limit)
	return if cut and cut <= #flat then string.sub(flat, 1, cut - 1) .. "…" else flat
end

local function treeLabel(project, worktree)
	local name = (Store.records("worktree-names")[project.id] or {})[worktree.path]
	local branch = worktree.branch or "detached HEAD"
	return if name then branch .. " (" .. name .. ")" else branch
end

-- Whether a worktree takes part in a family: a parent link, or sub-worktrees.
local function inFamily(entry, worktree)
	local branch = worktree.branch
	if not branch or not entry.parents then return false end
	if entry.parents[branch] then return true end
	for _, parent in entry.parents do
		if parent == branch then return true end
	end
	return false
end

local function ownerTree(entry, worktree)
	local ownerPath = owners(entry)[worktree.path]
	for _, tree in (ownerPath and entry.worktrees or {}) do
		if tree.path == ownerPath then return tree end
	end
	return nil
end

-- Whether agent coordination is on for a project's repository. Unknown (not
-- read yet) counts as off.
local function coordinating(project)
	local entry = project and cache[project.id]
	return entry ~= nil and entry.coordination == true
end

-- Sends what waits in the queues to the worktrees' overseer sessions. Tern
-- hands each message to the agent as a prompt, queued until it can take one.
local function flushRails(cx)
	local rails = railsState()
	local changed, delivered = false, false
	-- Rate-limit marks only matter for RAILS_RATE_S; panes come and go.
	for pane, at in rails.sentAt do
		if type(at) ~= "number" or os.time() - at >= RAILS_RATE_S then rails.sentAt[pane], changed = nil, true end
	end
	if next(rails.queue) == nil then
		if changed then tern.kv.set("rails", rails) end
		return
	end
	local agents, others = worktreeAgents(cx), windows.others(cx)
	for path, queue in rails.queue do
		local project, worktree = findWorktree(path)
		local pane = project and leadOf(cache[project.id], worktree, agents, others)
		local now = false
		for _, item in queue do now = now or item.now == true end
		if not project and not tern.fs.exists(path) then
			rails.queue[path], changed = nil, true
		elseif project and cache[project.id].coordination == false then
			-- Coordination was turned off: what was waiting goes too.
			rails.queue[path], changed = nil, true
		elseif pane and (now or os.time() - (rails.sentAt[paneKey(pane)] or 0) >= RAILS_RATE_S) then
			rails.queue[path], changed = nil, true
			rails.sentAt[paneKey(pane)] = os.time()
			local texts, attempts = {}, 0
			for _, item in queue do
				table.insert(texts, item.text)
				attempts = math.max(attempts, item.attempts or 0)
			end
			local text = if #texts == 1 then texts[1] else "Overseer: " .. #texts .. " updates.\n\n" .. table.concat(texts, "\n\n")
			local ok, err = pcall(function() cx.agents:ask(pane, text) end)
			if ok then
				rails.unread[path] = (rails.unread[path] or 0) + 1
				delivered = true
				oplog.write("info", { op = "relay", event = "delivered", path = path,
					detail = tostring(#texts) .. " message" .. (if #texts == 1 then "" else "s") })
			else
				oplog.write("warn", { op = "relay", event = "failed", path = path,
					detail = tostring(err) .. (if attempts + 1 < RAILS_ATTEMPTS then "; will retry" else "; gave up") })
				if attempts + 1 < RAILS_ATTEMPTS then
					for _, item in queue do item.attempts = attempts + 1 end
					rails.queue[path] = queue
				end
			end
		end
	end
	if changed then tern.kv.set("rails", rails) end
	if delivered then redraw(cx) end
end

-- Queues `text` for the overseer session of the worktree at `path`; it goes
-- out once the worktree has one and the rate limit allows (`now` skips the wait).
-- Nothing is queued for a repository with coordination off.
local function tell(cx, path, text, now)
	local project = findWorktree(path)
	if project and not coordinating(project) then return end
	local rails = railsState()
	local queue = rails.queue[path] or {}
	table.insert(queue, { text = text, at = os.time(), now = now or nil })
	while #queue > RAILS_QUEUE_MAX do table.remove(queue, 1) end
	rails.queue[path] = queue
	tern.kv.set("rails", rails)
	flushRails(cx)
end

-- Keeps `overseer-lead` true for worktrees in a family: a lead whose agent
-- stopped is cleared, and a worktree with one running agent gets it as lead.
-- With several and no lead, you pick one (Make overseer session). A lead
-- running in another window is that window's to keep. One write at a time,
-- the next when it's done: parallel `git config` writes fail on its lock.
local function syncLeads(cx, project, entry)
	if entry.coordination ~= true or not entry.leads or not entry.worktrees then return end
	if entry.leadWriting and not lost(entry.leadWriting) then return end
	entry.leadWriting = nil
	local agents, others = worktreeAgents(cx), windows.others(cx)
	for _, worktree in entry.worktrees do
		local branch = worktree.branch
		local lead = branch and entry.leads[branch]
		if branch and not (lead and others.panes[lead]) and inFamily(entry, worktree) then
			local pane = leadOf(entry, worktree, agents, others)
			local value = if pane then paneKey(pane) else nil
			if value ~= lead then
				entry.leads[branch] = value
				local started = tern.now()
				entry.leadWriting = started
				wt.set_var(project, branch, wt.LEAD_KEY, value, function(ok, err, nextCx)
					if entry.leadWriting == started then entry.leadWriting = nil end
					if not ok then tern.log.warn("Overseer: couldn't save the overseer session of " .. branch .. ": " .. tostring(err)) end
					if nextCx then
						syncLeads(nextCx, project, entry)
						flushRails(nextCx)
						redraw(nextCx)
					end
				end)
				return
			end
		end
	end
end

local function syncAllLeads(cx)
	windows.publish(cx, worktreeAgents(cx))
	for _, project in Store.projects() do
		local entry = cache[project.id]
		if entry then syncLeads(cx, project, entry) end
	end
	flushRails(cx)
end

-- Relays finished turns of sub-worktrees whose pull request is known: once per
-- PR and head commit, and only for turns that ended since Overseer has watched.
local function noticeFinished(cx, project, entry)
	local rails, changed = railsState(), false
	for _, worktree in (entry.worktrees or {}) do
		local told = rails.told[worktree.path]
		local pr = worktree.branch and entry.prs and entry.prs[worktree.branch]
		if told and told.finishedAt then
			local owner = ownerTree(entry, worktree)
			local key = pr and tostring(pr.number) .. "@" .. (worktree.head or "")
			if not owner or os.time() - told.finishedAt > RAILS_PR_WAIT_S then
				told.finishedAt, changed = nil, true
			elseif pr and told.pr ~= key then
				told.pr, told.finishedAt, changed = key, nil, true
				local said = oneLine(told.lastMessage, 300)
				tell(cx, owner.path, string.format(
					"Overseer: sub-worktree %s finished a turn with PR #%s (%s): %s. Its last message: \"%s\"",
					treeLabel(project, worktree), tostring(pr.number), tostring(pr.state), tostring(pr.url or ""), said))
			end
		end
	end
	if changed then
		-- tell() rewrote the store; merge what this pass changed into the latest.
		local latest = railsState()
		for path, told in rails.told do latest.told[path] = told end
		tern.kv.set("rails", latest)
	end
end

-- An agent's state changed: record check-ins, and relay a sub-worktree's
-- overseer session waiting, failing or finishing to its parent.
local function onAgentChange(cx, pane, kind)
	local agents = worktreeAgents(cx)
	local project, entry, worktree = nil, nil, nil
	for path, list in agents do
		for _, candidate in list do
			if candidate.pane == pane then
				project, worktree = findWorktree(path)
				entry = project and cache[project.id]
			end
		end
	end
	if not project or not coordinating(project) then return end
	local rails = railsState()
	local told = rails.told[worktree.path] or {}
	if kind == "working" then
		-- A new turn: a later wait or failure is news again.
		told.waiting, told.failed = nil, nil
	elseif kind ~= "waiting" then
		rails.checkin[worktree.path] = os.time()
	end
	local owner = leadOf(entry, worktree, agents, windows.others(cx)) == pane and ownerTree(entry, worktree)
	local text = nil
	-- Only the full agent list has its last reply; this runs once per state change.
	local said = ""
	for _, listed in cx.agents:list() do
		if listed.pane == pane then said = oneLine(listed.last_message, 300) end
	end
	local quoted = if said ~= "" then " Its last message: \"" .. said .. "\"" else ""
	if owner and kind == "waiting" and not told.waiting then
		told.waiting = true
		text = string.format(
			"Overseer: sub-worktree %s is waiting for an answer.%s\nAnswer with the overseer_family tool (action \"message\", to \"%s\").",
			treeLabel(project, worktree), quoted, worktree.branch)
	elseif owner and kind == "failed" and not told.failed then
		told.failed = true
		text = string.format("Overseer: sub-worktree %s's turn failed.%s", treeLabel(project, worktree), quoted)
	elseif owner and kind == "done" then
		told.finishedAt, told.lastMessage = os.time(), said
	end
	rails.told[worktree.path] = told
	tern.kv.set("rails", rails)
	if text then tell(cx, owner.path, text) end
	if kind == "done" then noticeFinished(cx, project, entry) end
	redraw(cx)
end

-- A parent branch moved: sub-worktrees built on its earlier commits hear about it.
local function noticeMoves(project, entry, previous)
	local ownerOf = owners(entry)
	for _, parent in entry.worktrees do
		local old = previous[parent.path]
		if old and parent.head and old ~= parent.head and parent.branch then
			for _, child in entry.worktrees do
				if ownerOf[child.path] == parent.path and child.branch then
					-- Built on it: the child has the parent's old tip, and that tip isn't on the base branch.
					wt.is_ancestor(project, old, child.branch, function(inChild)
						if not inChild then return end
						wt.is_ancestor(project, old, project.base, function(onBase)
							if onBase ~= false then return end
							wt.new_commits(project, old, parent.head, 5, function(lines, count, cx)
								if not cx then return end
								tell(cx, child.path, string.format(
									"Overseer: your parent %s moved: %s (%s). %s is built on it, so it may need rebasing onto %s.",
									parent.branch, if count == 0 then "history rewritten" else tostring(count) .. " new commit" .. (if count == 1 then "" else "s"),
									table.concat(lines, "; "), child.branch, parent.branch))
							end)
						end)
					end)
				end
			end
		end
	end
end

-- Briefs: overseer-subworktree --brief leaves the sub-task's first prompt as
-- overseer-brief.md in the new worktree's private git dir, and beside it
-- overseer-brief.from: the pane it ran in (`TERN_PANE`) and when.
local function briefFile(path)
	local ok, text = pcall(tern.fs.read, path .. "/.git", 4096)
	local gitdir = ok and type(text) == "string" and string.match(text, "^gitdir:%s*(.-)%s*$")
	if not gitdir then return nil end
	if string.sub(gitdir, 1, 1) ~= "/" then gitdir = path .. "/" .. gitdir end
	return gitdir .. "/overseer-brief.md"
end

-- Starts an omp session on a brief: in the worktree's session when it has one,
-- else a new bound session, without taking you away from what you're looking at.
local function startBrief(cx, project, worktree, file)
	local okRead, brief = pcall(tern.fs.read, file, 65536)
	if not okRead or type(brief) ~= "string" then return end
	local started = string.gsub(file, "%.md$", ".started.md")
	-- Tern runs the command through your shell; keep the path a single plain word.
	if string.find(started, "[^%w%._/%-]") then
		report(cx, "Its git directory path has characters a shell would split: " .. started, "Brief not started")
		return
	end
	-- Move it first, so the next refresh can't start it twice.
	local reportBack = if coordinating(project) then ": report back with the overseer_family tool (to: parent).\n" else ".\n"
	tern.fs.write(started, brief .. "\n\n---\nOverseer started this session from the brief your parent worktree left. "
		.. "This worktree (" .. worktree.branch .. ") is its sub-worktree" .. reportBack)
	tern.fs.remove(file)
	local ternBin = wt.find_executable("tern") or "/Applications/Tern.app/Contents/MacOS/tern"
	local session = Store.boundSession(worktree.path, Store.sessionsById(cx))
	local argv = { ternBin, "new" }
	if session then
		for _, arg in { "tab", string.format("%d", session.id) } do table.insert(argv, arg) end
	else
		for _, arg in { "session", project.name .. " / " .. worktree.branch } do table.insert(argv, arg) end
	end
	for _, arg in { "--window", cx:window_key(), "--json", "--cwd", worktree.path, "--", "omp", "@" .. started } do
		table.insert(argv, arg)
	end
	local ok, err = pcall(budget.process, "brief start", argv, { timeout_ms = 15000 }, function(result, nextCx)
		local parsed, value = pcall(tern.json.decode, result.stdout or "")
		if result.status ~= 0 or not parsed or type(value) ~= "table" then
			-- Put the brief back for the next refresh to try again.
			tern.fs.write(file, brief)
			tern.fs.remove(started)
			if nextCx then report(nextCx, tostring(result.stderr or "tern new failed"), "Brief not started") end
			oplog.write("warn", { op = "brief", event = "failed", project = project.name, branch = worktree.branch,
				detail = tostring(result.stderr or "tern new failed") })
			return
		end
		if not session and value.session and nextCx then
			local bindings = Store.records("sessions")
			local host = nil
			for _, listed in nextCx.sessions:list() do
				if listed.id == value.session then host = listed.host end
			end
			bindings[worktree.path] = { id = value.session, host = host, project = project.id }
			tern.kv.set("sessions", bindings)
		end
		pcall(tern.fs.remove, windows.briefFrom(file))
		oplog.write("info", { op = "brief", event = "started", project = project.name, branch = worktree.branch })
		if nextCx then
			nextCx:toast("info", "Sub-worktree started", treeLabel(project, worktree) .. " is working on its brief.")
			redraw(nextCx)
		end
	end)
	if not ok then
		tern.fs.write(file, brief)
		tern.fs.remove(started)
		report(cx, tostring(err), "Brief not started")
	end
end

-- A brief whose asking pane runs in another window is that window's to start
-- (windows.briefElsewhere).
local function startBriefs(cx, project, entry)
	for _, worktree in entry.worktrees do
		if worktree.branch and not worktree.is_main then
			local file = briefFile(worktree.path)
			if file and tern.fs.exists(file) and not windows.briefElsewhere(cx, file) then
				startBrief(cx, project, worktree, file)
			end
		end
	end
end

-- Makes the agent in `agentPane` the overseer session of the worktree at `path`.
local function makeLead(cx, path, agentPane)
	local project, worktree = findWorktree(path)
	if not project or not worktree.branch then report(cx, "Worktree not found. Refresh Projects."); return end
	if not coordinating(project) then report(cx, "Turn on agent coordination for this repository first.", "Agent coordination is off"); return end
	local pane = nil
	for _, agent in (worktreeAgents(cx)[path] or {}) do
		if agent.pane == agentPane then pane = agent.pane end
	end
	if not pane then report(cx, "That pane has no running agent."); return end
	local entry = cache[project.id]
	entry.leads = entry.leads or {}
	entry.leads[worktree.branch] = paneKey(pane)
	redraw(cx)
	wt.set_var(project, worktree.branch, wt.LEAD_KEY, paneKey(pane), function(ok, err, nextCx)
		if not ok and nextCx then report(nextCx, err, "Couldn't save the overseer session") end
		if nextCx then flushRails(nextCx) end
	end)
end

-- Messages agents leave for their relatives (the overseer_family tool): one
-- JSON file per message in <repository git dir>/overseer/outbox/, delivered
-- to the recipient worktree's overseer session and then removed. Only for
-- repositories with coordination on; until it's on, files stay put.
local MAIL_MAX_BYTES = 16384

local function deliverMail(cx)
	for _, project in Store.projects() do
		local entry = cache[project.id]
		if coordinating(project) and entry.worktrees and #entry.worktrees > 0 then
			local dir = project.id .. "/overseer/outbox"
			local listed, names = pcall(tern.fs.list, dir)
			for _, name in (if listed then names else {}) do
				if string.sub(name, -5) == ".json" then
					local file = dir .. "/" .. name
					local read, text = pcall(tern.fs.read, file, MAIL_MAX_BYTES)
					local decoded, mail = false, nil
					if read then decoded, mail = pcall(tern.json.decode, text) end
					local valid = decoded and type(mail) == "table" and type(mail.to) == "string"
						and type(mail.text) == "string" and string.find(mail.text, "%S") ~= nil
						and type(mail.from) == "table" and type(mail.from.branch) == "string"
					if not valid then
						oplog.write("warn", { op = "message", event = "unreadable", project = project.name, detail = name })
					else
						local ownerOf, target, sender = owners(entry), nil, nil
						for _, tree in entry.worktrees do
							if tree.branch == mail.to then target = tree end
							if tree.branch == mail.from.branch then sender = tree end
						end
						if target then
							local relation = if sender and ownerOf[target.path] == sender.path then "parent"
								elseif sender and ownerOf[sender.path] == target.path then "sub-worktree"
								else "relative"
							oplog.write("info", { op = "message", event = "queued", project = project.name, branch = mail.to,
								detail = "from " .. mail.from.branch })
							tell(cx, target.path, string.format(
								"Overseer: message from the overseer session of %s (your %s):\n\n%s\n\n(Reply with the overseer_family tool: action \"message\", to \"%s\".)",
								mail.from.branch, relation, mail.text, mail.from.branch), true)
						else
							oplog.write("warn", { op = "message", event = "undeliverable", project = project.name, branch = mail.to,
								detail = "from " .. mail.from.branch .. ": no worktree on that branch" })
						end
					end
					pcall(tern.fs.remove, file)
				end
			end
		end
	end
end

-- 2.4.0 made coordination opt-in. Once per repository, a project that already
-- used it (an overseer session on record, or relays in Overseer's state) keeps
-- it on; every other project starts off.
local function railsAfterSwitch(cx, project, entry)
	local migrated = Store.records("coordination-migrated")
	if migrated[project.id] or entry.migrating then return end
	-- Judge only with the listing and the links in.
	if not entry.worktrees or #entry.worktrees == 0 or not entry.leads then return end
	local used = entry.coordination == true or next(entry.leads) ~= nil
	if not used then
		local rails = railsState()
		for _, worktree in entry.worktrees do
			for _, key in { "queue", "unread", "checkin", "told" } do
				if rails[key][worktree.path] ~= nil then used = true end
			end
		end
	end
	local function done()
		local latest = Store.records("coordination-migrated")
		latest[project.id] = true
		tern.kv.set("coordination-migrated", latest)
	end
	if entry.coordination == true or not used then done(); return end
	entry.migrating = true
	wt.set_coordination(project, true, function(ok, err, nextCx)
		entry.migrating = nil
		if not ok then
			tern.log.warn("Overseer: couldn't keep agent coordination on for " .. project.name .. ": " .. tostring(err))
			return
		end
		entry.coordination = true
		done()
		oplog.write("info", { op = "coordination", event = "on", project = project.name,
			detail = "kept on: this repository used it before coordination became opt-in" })
		if nextCx then redraw(nextCx) end
	end)
end

local function railsAfterListing(cx, project, entry, previous)
	Lineage.follow(project, entry, redraw)
	noticeMoves(project, entry, previous)
	-- `tern new session` opens on the shown host, and the brief is for this one.
	if cx.hosts:current().kind == "local" then startBriefs(cx, project, entry) end
	syncLeads(cx, project, entry)
	if entry.coordination ~= nil then railsAfterSwitch(cx, project, entry) end
	flushRails(cx)
end

local function railsAfterLinks(cx, project, entry)
	syncLeads(cx, project, entry)
	flushRails(cx)
end

local function railsAfterPullRequests(cx, project, entry)
	noticeFinished(cx, project, entry)
end

return {
	init = init,
	coordinating = coordinating,
	deliverMail = deliverMail,
	flushRails = flushRails,
	leadOf = leadOf,
	makeLead = makeLead,
	onAgentChange = onAgentChange,
	owners = owners,
	railsAfterLinks = railsAfterLinks,
	railsAfterListing = railsAfterListing,
	railsAfterPullRequests = railsAfterPullRequests,
	railsAfterSwitch = railsAfterSwitch,
	railsState = railsState,
	syncAllLeads = syncAllLeads,
	worktreeAgents = worktreeAgents,
}
