local Ended = require("./ended")
local Sort = require("./sort")
local Ended = require("./ended")

local View = {}

-- The panel's nodes are built here as the plain `{k, p, c}` tables tern.ui's
-- builders return. `tern.ui.node` converts the whole subtree it's given on
-- every call, so a nested panel paid for each node once per ancestor: 6.5 of
-- a 7 ms render in a 16-worktree panel, against 0.5 ms here. Leaves (spans,
-- the operation log's table) still come from tern.ui.
local function spans(value)
	if type(value) == "string" then return { { t = value } } end
	if value.t then return { value } end
	local list = table.create(#value)
	for index, span in value do
		list[index] = if type(span) == "string" then { t = span } else span
	end
	return list
end

local ui = {
	span = tern.ui.span,
	table = tern.ui.table,
	node = function(kind, props, children)
		return { k = kind, p = props, c = if children and #children > 0 then children else nil }
	end,
	el = function(tag, props, children)
		props = props or {}
		props.tag = tag
		return { k = "el", p = props, c = if children and #children > 0 then children else nil }
	end,
	button = function(label, props)
		props = props or {}
		props.text = label or ""
		return { k = "button", p = props }
	end,
	card = function(head, children, props)
		props = props or {}
		props.head = spans(head)
		return { k = "card", p = props, c = if #children > 0 then children else nil }
	end,
}

-- Paths and project ids as hex, for keys. Every draw asks for each row's, so
-- they're kept: one entry per path ever shown.
local hexKeys = {}
local function safeKey(value)
	local key = hexKeys[value]
	if not key then
		key = string.gsub(value, ".", function(byte)
			return string.format("%02x", string.byte(byte))
		end)
		hexKeys[value] = key
	end
	return key
end

local function unhex(hex)
	if not hex or #hex % 2 ~= 0 then return nil end
	return (string.gsub(hex, "..", function(byte)
		return string.char(tonumber(byte, 16))
	end))
end

-- Menu rows send only their id; the target comes from the keyed row node the
-- menu belongs to, so ids stay plain and paths never travel through labels.
function View.worktreePath(node)
	return unhex(type(node) == "string" and node:match("%.w(%x+)%.row$") or nil)
end

function View.projectId(node)
	return unhex(type(node) == "string" and node:match("%.p(%x+)%.header$") or nil)
end

-- A group's name, from the id of its card (`g<hex>`) or of a node right in it.
function View.groupName(node)
	if type(node) ~= "string" then return nil end
	return unhex(node:match("%f[%w]g(%x+)%.%a+$") or node:match("%f[%w]g(%x+)$"))
end

-- The project ({ project = id }) or group ({ group = name }) whose card has
-- this id: what a drag moved, or the project it was let go on.
function View.card(node)
	local id = unhex(type(node) == "string" and node:match("%f[%w]p(%x+)$") or nil)
	if id then return { project = id } end
	local name = View.groupName(node)
	return if name then { group = name } else nil
end

-- A tab row's worktree path and pane id, from its node id (`…w<hex>.tab<pane>`).
function View.tabTarget(node)
	if type(node) ~= "string" then return nil, nil end
	local hex, pane = node:match("%.w(%x+)%.tab(%d+)$")
	return unhex(hex), tonumber(pane)
end

local function text(key, value, role, props)
	props = props or {}
	props.key, props.text, props.role = key, value, role
	return ui.node("text", props)
end

-- Tern's own button: its look, sizes, toggle, spinner and keycaps come from
-- `variant`, `size`, `on`, `busy` and `keys`, with no CSS of ours.
local function button(key, label, action, props)
	props = props or {}
	props.key, props.actions = key, { click = action }
	return ui.button(label, props)
end

local function badge(key, label, tone, title)
	return ui.node("badge", { key = key, text = label, tone = tone, title = title })
end

local PR_STATES = {
	draft = { role = "overseer.prDraft", label = "Draft", labelRole = "overseer.prLabelDraft" },
	open = { role = "overseer.prOpen", label = "Open", labelRole = "overseer.prLabelOpen" },
	merged = { role = "overseer.prMerged", label = "Merged", labelRole = "overseer.prLabelMerged" },
	closed = { role = "overseer.prClosed", label = "Closed", labelRole = "overseer.prLabelClosed" },
}

-- How each agent state shows: on the worktree row (a filled mark, or a
-- turning ring for working) and on its pane's row (a small dot, or the ring,
-- and a label).
local AGENT_STATUS = {
	waiting = {
		role = "overseer.statusWaiting", title = "Agent waiting for you",
		tabRole = "overseer.dotTabWaiting", label = "Waiting", labelTone = "warning",
	},
	failed = {
		role = "overseer.statusFailed", title = "Agent failed",
		tabRole = "overseer.dotTabFailed", label = "Failed", labelTone = "error",
	},
	done = {
		role = "overseer.statusDone", title = "Agent finished",
		tabRole = "overseer.dotTabDone", label = "Done", labelTone = "success",
	},
	working = {
		role = "overseer.dotAgent", title = "Agent working",
		tabRole = "overseer.dotTabAgent", label = "Working", labelTone = "accent",
	},
	running = {
		role = "overseer.dotAgent", title = "A program it started is running",
		tabRole = "overseer.dotTabAgent", label = "Running", labelTone = "accent",
	},
}

-- Confirm strips: a destructive one is error-toned with a danger button; a
-- consequential one is accent-toned with the screen's one primary button.
local CONFIRMATIONS = {
	delete = {
		title = "Delete worktree with uncommitted changes?", confirm = "Force delete", keep = "Keep this worktree and session",
		icon = "trash", tone = "error", variant = "danger",
		detail = "Force deleting removes these changes and the directory's ignored files for good. Keeps Git branches and commits. Its session closes after successful removal. Stop file-writing tasks first.",
		detailDeleteBranches = "Force deleting removes these changes and the directory's ignored files for good. Keeps commits, and the branch unless it's merged. Its session closes after successful removal. Stop file-writing tasks first.",
	},
	-- Clean, but something runs there (another machine's worktrees only).
	["delete-running"] = {
		title = "Delete worktree while programs run in it?", confirm = "Delete anyway", keep = "Keep this worktree and session",
		icon = "trash", tone = "error", variant = "danger",
		detail = "They lose the worktree's files, and those started from its session end with it. Deletes the directory's ignored files for good; keeps Git branches and commits.",
		detailDeleteBranches = "They lose the worktree's files, and those started from its session end with it. Deletes the directory's ignored files for good; keeps commits, and the branch unless it's merged.",
	},
	["remove-project"] = {
		title = "Remove project?", confirm = "Remove project", keep = "Keep this project",
		icon = "folder-minus", tone = "accent", variant = "primary",
		detail = "Stops showing this repository in Projects. Keeps the repository, its worktrees, branches and open sessions. Adding it again restores its names and Ice Box.",
	},
	["coordination-on"] = {
		title = "Turn on agent coordination", confirm = "Turn on", keep = "Not now",
		icon = "message", tone = "accent", variant = "primary", hidePath = true, subject = "Repository",
		lead = "The agents of a task and its sub-worktrees stay in touch.",
		points = {
			"The task's agent is woken when a sub-worktree's agent needs an answer, fails or opens a pull request.",
			"Sub-worktrees hear when their parent's branch moves.",
			"Agents can message each other; omp agents also see their family's news before each prompt.",
		},
		detail = "Messages only inform; nothing acts on them. Turn it off from this menu any time.",
	},
	-- A worktree with sub-worktrees: delete it alone (they move to the top
	-- level) or with them. Either way it then gets its own clean/dirty check.
	["delete-family"] = {
		title = "Delete worktree and its sub-worktrees?", confirm = "Delete only this", keep = "Keep everything",
		confirmAll = "Delete all", icon = "trash", tone = "error", variant = "default",
		detail = "Delete all also removes each sub-worktree without uncommitted changes; one with changes is kept. Kept sub-worktrees, or all of them with Delete only this, move to the top level. Branches are always kept, and this worktree still asks before losing uncommitted changes.",
		detailDeleteBranches = "Delete all also removes each sub-worktree without uncommitted changes; one with changes is kept. Kept sub-worktrees, or all of them with Delete only this, move to the top level. Merged branches are deleted too, unmerged ones kept, and this worktree still asks before losing uncommitted changes.",
	},
}

-- A folded parent's badge takes the tone of the sub-worktree agent that most needs you.
local CHILD_TONES = { waiting = "warning", failed = "error", done = "success", working = "accent", running = "accent" }

local function dot(key, role)
	return ui.el("div", { key = key, role = role })
end

local function basename(path)
	return path:match("([^/]+)/*$") or path
end

local function plural(n, word)
	return tostring(n) .. " " .. word .. (if n == 1 then "" else "s")
end

-- What a forced deletion loses, like `git status --short` with line counts:
-- the status code in amber, the path with its directory muted, the counts
-- green and red. It scrolls past a dozen lines.
local function changeList(changes)
	local rows = {}
	for index, file in ipairs(changes.files) do
		local spans = { ui.span(file.code, "warning"), " ", ui.span(file.path, "path") }
		if file.added and file.added > 0 then
			table.insert(spans, ui.span("  +" .. tostring(file.added), "success"))
		end
		if file.deleted and file.deleted > 0 then
			table.insert(spans, ui.span("  −" .. tostring(file.deleted), "error"))
		end
		table.insert(rows, ui.node("text", { key = "c" .. tostring(index), spans = spans, wrap = "none", truncate = "middle" }))
	end
	local hidden = changes.total - #changes.files
	if hidden > 0 then
		table.insert(rows, ui.node("text", { key = "more", spans = { ui.span("… and " .. tostring(hidden) .. " more", "muted") } }))
	end
	return ui.node("col", { key = "changes", role = "overseer.changes", gap = "xs" }, {
		ui.node("text", { key = "summary", spans = { ui.span(plural(changes.total, "uncommitted change"), "strong") } }),
		ui.node("scroll", { key = "list", max = { h = "12lines" } }, rows),
	})
end

local function programList(programs)
	local rows = {}
	for index, program in ipairs(programs) do
		table.insert(rows, ui.node("text", {
			key = "r" .. tostring(index), spans = { ui.span(program.pid, "warning"), " ", ui.span(program.command) },
			wrap = "none", truncate = "end", title = program.command,
		}))
	end
	return ui.node("col", { key = "programs", role = "overseer.changes", gap = "xs" }, {
		ui.node("text", { key = "summary", spans = { ui.span(plural(#programs, "running program"), "strong") } }),
		ui.node("scroll", { key = "list", max = { h = "8lines" } }, rows),
	})
end

-- The row's hover text: everything the minimal row leaves out. Lines without
-- anything to say are omitted.
local function details(worktree, branch)
	local lines = { branch, worktree.path, "" }
	if worktree.conflicts then table.insert(lines, "Merge conflicts: resolve them before continuing") end
	local changes = worktree.changes
	if worktree.status_unknown then
		table.insert(lines, "Working-tree status: Unknown")
	elseif not changes then
		table.insert(lines, "Checking working-tree status…")
	elseif worktree.dirty then
		local kinds = {}
		for _, kind in { { "staged", "staged" }, { "modified", "edited" }, { "renamed", "renamed" },
			{ "deleted", "deleted" }, { "untracked", "new files" } } do
			if changes[kind[1]] then table.insert(kinds, kind[2]) end
		end
		if #kinds > 0 then table.insert(lines, "Uncommitted: " .. table.concat(kinds, ", ")) end
	else
		table.insert(lines, "No uncommitted changes")
	end
	local pr = worktree.pr and PR_STATES[worktree.pr.state]
	if pr then table.insert(lines, "PR #" .. tostring(worktree.pr.number) .. " · " .. pr.label) end
	if worktree.otherPrs then
		table.insert(lines, plural(#worktree.otherPrs, if pr then "more open PR" else "open PR") .. " from this worktree")
	end
	if worktree.session then
		local panes = #(worktree.tabs or {})
		local agent = AGENT_STATUS[worktree.agent]
		table.insert(lines, "Session: " .. plural(panes, "pane") .. (if agent then " · " .. string.lower(agent.title) else ""))
	else
		table.insert(lines, "No session · click to open")
	end
	for index, program in worktree.programs or {} do
		if index > 3 then table.insert(lines, "… and " .. plural(#worktree.programs - 3, "more program")); break end
		table.insert(lines, "Running · " .. Ended.label(program.seconds) .. " · " .. string.sub(program.command, 1, 80))
	end
	if worktree.iced then table.insert(lines, "In the Ice Box") end
	return table.concat(lines, "\n")
end

local function statusMark(worktree)
	if worktree.iced then
		return text("status", "🧊", "overseer.iceMark", { title = "In the Ice Box" })
	elseif worktree.deleting then
		return ui.el("div", { key = "status", role = "overseer.dotDeleting", title = "Deleting" })
	elseif worktree.checking then
		return ui.el("div", { key = "status", role = "overseer.dotBusy", title = "Checking before deletion" })
	elseif worktree.creating then
		return ui.el("div", { key = "status", role = "overseer.dotCreating", title = "Creating" })
	elseif AGENT_STATUS[worktree.agent] then
		local agent = AGENT_STATUS[worktree.agent]
		return ui.el("div", { key = "status", role = agent.role, title = agent.title })
	end
	return ui.el("div", {
		key = "status", role = if worktree.session then "overseer.dotOpen" else "overseer.dotIdle",
		title = if worktree.session then "Session open" else "No session",
	})
end

-- A tab's name as the panel shows it: what the row around it already says is
-- dropped (the full name stays in the tooltip).
local function shortTabName(name)
	-- Everything below cuts at a " · "; most names have none.
	if not string.find(name, " · ", 1, true) then return name end
	-- A GitHub pull request page: "<title> by <user> · Pull Request #12 · owner/repo" → "#12 <title>".
	local title, number = name:match("^(.-) by [%w%-]+ · Pull Request #(%d+) · [%w%-%.]+/[%w%-%.]+$")
	if title then return "#" .. number .. " " .. title end
	-- Any other GitHub page ends with its repository.
	local short = name:gsub(" · [%w%-%.]+/[%w%-%.]+$", "")
	-- omp ends a session title with its pull request, which the worktree row links already.
	short = short:gsub(" · #%d+$", "")
	return short
end

-- Only the worktree you're in offers its panes one by one. In any other, a
-- pane's row does what the worktree's own row does (`click`), so a click
-- anywhere on its card opens the worktree.
local function appendTabs(children, tabs, active, click)
	for _, tab in ipairs(tabs or {}) do
		local agent = AGENT_STATUS[tab.agent]
		local tabChildren = {
			dot("dot", if agent then agent.tabRole elseif tab.busy then "overseer.dotTabBusy" else "overseer.dotTab"),
			text("name", shortTabName(tab.name), "overseer.tabName", { grow = 1 }),
		}
		if tab.ended then
			table.insert(tabChildren, text("ended", tab.ended, "overseer.tabEnded", {
				basis = "content", title = "Last finished " .. tab.endedAt,
			}))
		end
		-- State labels keep their width (`basis = "content"`): a long name truncates instead.
		if agent and agent.label then
			table.insert(tabChildren, badge("state", agent.label, agent.labelTone))
		elseif not agent and tab.busy then
			table.insert(tabChildren, ui.node("text", { key = "busy", basis = "content", spans = { ui.span("Running", "warning") } }))
		end
		-- The session Overseer's messages for this worktree go to.
		if tab.lead then
			table.insert(tabChildren, badge("lead", "Overseer", "accent",
				"Overseer session: Overseer's messages for this worktree go here"))
		end
		if not tab.pane then
			table.insert(tabChildren, ui.node("text", { key = "unavailable", basis = "content", spans = { ui.span("No pane", "muted") } }))
		end
		table.insert(children, ui.node("row", {
			key = "tab" .. string.format("%d", tab.pane), role = "overseer.tabRow",
			mark = if active then nil else "whole",
			title = if not active then tab.name elseif tab.pane then "Focus " .. tab.name else "This tab has no focusable pane",
			actions = {
				click = if not active then click elseif tab.pane then "tab=" .. tostring(tab.pane) else nil,
				menu = if tab.canLead then { { id = "make-lead", label = "Make overseer session", icon = "eye" } } else nil,
			},
		}, tabChildren))
	end
end

-- A session whose worktree was removed outside Overseer. Clicking still shows
-- it (an agent's last reply may be there); its only menu entry closes it.
local function goneNode(worktree, activePath)
	local summary = ui.node("col", {
		key = "row", role = "overseer.worktreeRow",
		title = worktree.label .. "\n" .. worktree.path .. "\n\nThis worktree was removed outside Overseer. Close its session from the menu.",
		aria = worktree.label .. ", worktree removed, session open",
		actions = {
			click = "open-worktree=" .. worktree.path,
			menu = { { id = "close-session", label = "Close session", icon = "x" } },
		},
	}, {
		ui.node("row", { key = "head", role = "overseer.worktreeHead" }, {
			statusMark(worktree),
			text("branch", worktree.label, "overseer.branch"),
			ui.node("row", { key = "spacer", grow = 1 }, {}),
			badge("gone", "Worktree gone", "warning"),
		}),
		text("subtitle", basename(worktree.path), "overseer.worktreeSubtitle"),
	})
	local children = { summary }
	appendTabs(children, worktree.tabs, activePath == worktree.path, "open-worktree=" .. worktree.path)
	return ui.node("col", {
		key = "w" .. safeKey(worktree.path), role = "overseer.worktree",
		mark = if activePath == worktree.path then "active" else nil,
	}, children)
end

local function elapsed(seconds)
	if seconds < 60 then return tostring(seconds) .. "s" end
	return string.format("%dm %02ds", seconds // 60, seconds % 60)
end

-- A creation's subtitle: how long it has run (in 5 s steps, so the row
-- redraws only that often), then what it's doing or why it may need you.
local function creatingSubtitle(state)
	local parts = { "creating", elapsed(state.elapsed // 5 * 5) }
	if state.asking then
		table.insert(parts, "asking a question in its setup tab")
	elseif state.quiet then
		table.insert(parts, "no output for " .. elapsed(state.quiet // 5 * 5))
	elseif state.step then
		table.insert(parts, state.step)
	end
	return table.concat(parts, " · ")
end

local function creatingTitle(state)
	local lines = { "Creating " .. state.label, "Running for " .. elapsed(state.elapsed) }
	if state.step then table.insert(lines, "Last: " .. state.step) end
	if state.asking then
		table.insert(lines, "")
		table.insert(lines, "It's asking a question in its setup tab, such as a hook approval.")
	elseif state.needsYou then
		table.insert(lines, "")
		table.insert(lines, "No output for a while: it may be waiting for an answer, such as a hook approval.")
	end
	table.insert(lines, "")
	table.insert(lines, "Click to open its setup tab.")
	return table.concat(lines, "\n")
end

-- The worktree's right-click menu: what it is, how it's kept, then what ends it.
local function worktreeMenu(worktree)
	if worktree.deleting or worktree.checking or worktree.creating then return {} end
	local menu = {}
	-- On another machine Overseer runs only Git (see remote.luau).
	if worktree.remote then
		table.insert(menu, { id = "rename", label = "Rename…", icon = "pen" })
		if worktree.iceboxEnabled ~= false then
			table.insert(menu, if worktree.iced
				then { id = "icebox-remove", label = "Remove from Ice Box", icon = "box" }
				else { id = "icebox-add", label = "Add to Ice Box", icon = "box" })
		end
		table.insert(menu, { id = "remove-worktree", label = "Remove from Projects", icon = "folder-minus" })
		if worktree.session or not worktree.is_main then table.insert(menu, "-") end
		if worktree.session then table.insert(menu, { id = "close-session", label = "Close session", icon = "x" }) end
		if not worktree.is_main then
			table.insert(menu, { id = "delete-worktree", label = "Delete worktree", icon = "trash", danger = true })
		end
		return menu
	end
	if worktree.pr then table.insert(menu, { id = "visualize", label = "Visualize PR", icon = "merge" }) end
	table.insert(menu, { id = "rename", label = "Rename…", icon = "pen" })
	-- Only a top-level worktree owns sub-worktrees; the primary checkout owns none.
	if worktree.branch and not worktree.is_main and not worktree.owned then
		table.insert(menu, { id = "create-child", label = "Create sub-worktree…", icon = "plus" })
	end
	if not worktree.is_main then
		if worktree.iceboxEnabled ~= false then
			table.insert(menu, if worktree.iced
				then { id = "icebox-remove", label = "Remove from Ice Box", icon = "box" }
				else { id = "icebox-add", label = "Add to Ice Box", icon = "box" })
		end
		if worktree.branch then
			table.insert(menu, { id = "move-under", label = "Move under…", icon = "corner-down-right" })
		end
		if worktree.parentLink then
			table.insert(menu, { id = "make-top-level", label = "Make top-level", icon = "arrow-up" })
		end
		table.insert(menu, { id = "remove-worktree", label = "Remove from Projects", icon = "folder-minus" })
	end
	if worktree.session or not worktree.is_main then table.insert(menu, "-") end
	if worktree.session then table.insert(menu, { id = "close-session", label = "Close session", icon = "x" }) end
	if not worktree.is_main then
		table.insert(menu, { id = "delete-worktree", label = "Delete worktree", icon = "trash", danger = true })
	end
	return menu
end

local function worktreeNode(worktree, activePath)
	local branch = worktree.branch or "Detached HEAD"
	local label = worktree.displayName or branch
	local active = activePath == worktree.path
	local head = {
		statusMark(worktree),
		text("branch", label, "overseer.branch"),
	}
	-- The conflicts badge already says the worktree has unfinished changes.
	if worktree.status_unknown and not worktree.creating then
		table.insert(head, badge("unknown", "Unknown", "neutral", "Working-tree status unavailable"))
	elseif worktree.dirty and not worktree.conflicts then
		table.insert(head, text("dirty", "✱", "overseer.dirtyMark", { title = "Uncommitted changes" }))
	end
	if worktree.is_main then
		table.insert(head, badge("primary", "Primary", "neutral"))
	end
	-- Folds the worktree to its name: no second line, panes or sub-worktrees.
	-- The number counts the sub-worktrees; the row's own mark covers its panes.
	-- One being created keeps the line that says what setup is doing.
	local folded = worktree.folded and not worktree.creating
	if not worktree.creating then
		local count = #(worktree.children or {})
		local toggle = (if folded then "Expand " else "Collapse ") .. label
		table.insert(head, ui.node("row", {
			key = "fold", role = "overseer.fold",
			title = toggle .. (if count > 0 then "\n" .. plural(count, "sub-worktree") else ""), aria = toggle,
			actions = { click = "fold=" .. worktree.path },
		}, {
			ui.node("icon", { key = "chev", name = if folded then "chev-r" else "chev" }),
			if count > 0 then badge("count", tostring(count),
				if folded then CHILD_TONES[worktree.childAgent] or "muted" else "muted") else nil,
		}))
	end
	-- Messages Overseer passed to this worktree's session since you last looked at it.
	if worktree.unread then
		table.insert(head, badge("unread", tostring(worktree.unread) .. " new", "accent",
			plural(worktree.unread, "Overseer update") .. " for this worktree's session since you last looked"))
	end
	-- Pushes the remaining badges to the row's right edge.
	table.insert(head, ui.node("row", { key = "spacer", grow = 1 }, {}))
	if worktree.conflicts then
		table.insert(head, badge("conflicts", "Conflicts", "error", "Merge conflicts"))
	end
	if worktree.creating then
		local state = worktree.creating
		table.insert(head, badge("creating", if state.needsYou then "Needs you?" else "Creating",
			if state.needsYou then "error" else "warning", creatingTitle(state)))
	elseif worktree.deleting then
		table.insert(head, badge("deleting", "Deleting", "error"))
	elseif worktree.checking then
		table.insert(head, badge("checking", "Checking", "warning"))
	elseif not worktree.session then
		table.insert(head, text("open", "Open", "overseer.openHint"))
	end
	-- The pull request (its number label, when Settings turns it on, then its
	-- icon) and the Linear ticket sit together. The icons are plain elements
	-- with a click (an HTML button would take Tern's chip look).
	local links = {}
	local pr = worktree.pr and PR_STATES[worktree.pr.state]
	-- With others, from branches this worktree had checked out before or a
	-- second one of its branch (see pulls.luau), only their count shows, its
	-- own included and in its own's state color.
	if worktree.otherPrs then
		local count = #worktree.otherPrs + (if pr then 1 else 0)
		local lines = { plural(count, "pull request") .. " from this worktree" }
		if pr then
			table.insert(lines, "#" .. tostring(worktree.pr.number) .. " · " .. pr.label .. " · this branch")
		end
		for _, other in worktree.otherPrs do
			table.insert(lines, "#" .. tostring(other.number) .. " · " .. PR_STATES[other.state].label .. " · " .. other.title)
		end
		table.insert(links, ui.node("badge", {
			key = "otherPrs", role = if pr then pr.labelRole else "overseer.otherPrs",
			tone = if pr then "accent" else "muted",
			text = if count > 1 then "+" .. tostring(count) else "1 PR",
			title = table.concat(lines, "\n"), actions = { click = "pull-requests=" .. worktree.path },
		}))
	elseif pr then
		local summary = "#" .. tostring(worktree.pr.number) .. " · " .. pr.label
		local open = "link=" .. worktree.pr.url
		if worktree.prLabel then
			table.insert(links, ui.node("badge", {
				key = "prLabel", role = pr.labelRole, text = "PR#" .. tostring(worktree.pr.number), tone = "accent",
				title = summary .. " — open on GitHub", actions = { click = open },
			}))
		end
		table.insert(links, ui.el("div", {
			key = "pr", role = pr.role, title = summary .. " — open on GitHub",
			aria = "Pull request " .. summary, actions = { click = open },
		}))
	end
	if worktree.ticket then
		table.insert(links, ui.el("div", {
			key = "linear", role = "overseer.linear", title = worktree.ticket.id .. " — open in Linear",
			aria = "Linear ticket " .. worktree.ticket.id, actions = { click = "link=" .. worktree.ticket.url },
		}))
	end
	if #links > 0 then
		table.insert(head, ui.node("row", { key = "links", role = "overseer.links" }, links))
	end
	-- A renamed row keeps its branch visible; otherwise the directory helps
	-- tell apart worktrees whose branch names share a long ticket prefix. The
	-- primary checkout's Primary badge already says what it is.
	local subtitle = if worktree.creating then creatingSubtitle(worktree.creating)
		elseif worktree.displayName then branch
		else basename(worktree.path)
	-- A sub-worktree also says when its session last finished a turn.
	if worktree.checkin and not worktree.creating then subtitle ..= " · checked in " .. worktree.checkin end
	-- While setup runs, the row leads to the setup tab, not into the worktree.
	local click = if worktree.deleting then nil
		elseif worktree.creating then "tab=" .. tostring(worktree.creating.pane)
		else "open-worktree=" .. worktree.path
	local summary = ui.node("col", {
		key = "row", role = "overseer.worktreeRow",
		title = if worktree.creating then creatingTitle(worktree.creating) else details(worktree, branch),
		aria = label .. (if worktree.creating then ", creating"
				elseif AGENT_STATUS[worktree.agent] then ", " .. string.lower(AGENT_STATUS[worktree.agent].title)
				elseif worktree.session then ", session open"
				else ", open session")
			.. (if worktree.status_unknown and not worktree.creating then ", unknown working-tree status"
				elseif worktree.conflicts then ", merge conflicts" elseif worktree.dirty then ", uncommitted changes" else "")
			.. (if worktree.iced then ", in the Ice Box" else ""),
		actions = {
			click = click,
			menu = worktreeMenu(worktree),
		},
	}, {
		ui.node("row", { key = "head", role = "overseer.worktreeHead" }, head),
		if not folded then text("subtitle", subtitle, "overseer.worktreeSubtitle") else nil,
	})
	local children = { summary }
	if not folded then appendTabs(children, worktree.tabs, active, click) end
	return ui.node("col", {
		key = "w" .. safeKey(worktree.path), role = "overseer.worktree",
		mark = if active then "active" else nil,
	}, children)
end

-- "1.9 GB", or megabytes below that.
local function size(kb)
	if kb >= 1048576 then return string.format("%.1f GB", kb / 1048576) end
	return string.format("%d MB", math.ceil(kb / 1024))
end

-- Clean up merged worktrees… (cleanup.luau): the finished worktrees by folder,
-- each with a box to tick, and one button for the ticked ones.
local function cleanupNode(request, deleteBranches)
	local body = { ui.node("text", { key = "name", spans = { ui.span(request.label, "strong") } }) }
	local cancel = button("cancel", "Cancel", "cancel=" .. request.id, { variant = "quiet", title = "Keep all worktrees" })
	local buttons = { cancel }
	if request.scanning then
		table.insert(body, ui.node("shimmer", { key = "scanning", text = "Looking for finished worktrees…" }))
	else
		local rows, folders, picked, total, measured = {}, {}, 0, 0, true
		for _, item in ipairs(request.items) do
			local folder = folders[item.folder] or { count = 0, picked = 0 }
			folders[item.folder] = folder
			folder.count += 1
			if item.picked then
				folder.picked += 1
				picked += 1
				total += item.kb or 0
				measured = measured and item.kb ~= nil
			end
		end
		local function box(on)
			return ui.el("div", { key = "box", role = if on then "overseer.boxOn" else "overseer.box" })
		end
		local shown = nil
		for index, item in ipairs(request.items) do
			if item.folder ~= shown then
				shown = item.folder
				local folder = folders[shown]
				table.insert(rows, ui.node("row", {
					key = "f" .. tostring(index), role = "overseer.cleanupFolder",
					title = "Select every worktree in " .. shown, actions = { click = "cleanup-folder=" .. shown },
				}, {
					box(folder.picked == folder.count),
					ui.node("text", { key = "name", grow = 1, spans = { ui.span(shown, "path") }, wrap = "none", truncate = "middle" }),
					ui.node("text", { key = "count", basis = "content", spans = { ui.span(tostring(folder.count), "muted") } }),
				}))
			end
			local cells = {
				box(item.picked),
				ui.node("text", { key = "name", grow = 1, spans = { ui.span(item.label) }, wrap = "none", truncate = "end" }),
			}
			if item.env then table.insert(cells, badge("env", ".env", "warning")) end
			table.insert(cells, ui.node("text", {
				key = "size", basis = "content", spans = { ui.span(if item.kb then size(item.kb) else "…", "muted") },
			}))
			table.insert(rows, ui.node("row", {
				key = "i" .. tostring(index), role = "overseer.cleanupItem",
				title = item.path .. "\nPR #" .. tostring(item.pr) .. " is merged"
					.. (if item.env then "\nHas an .env file that Git ignores: deleting loses it" else ""),
				actions = { click = "cleanup-pick=" .. tostring(index) },
			}, cells))
		end
		table.insert(body, ui.node("text", { key = "lead", spans = { ui.span(
			"Their pull request is merged, and they have no uncommitted changes, open session or running program.") } }))
		table.insert(body, ui.node("scroll", { key = "list", role = "overseer.cleanupList", max = { h = "18lines" } }, rows))
		table.insert(body, ui.node("text", { key = "detail", spans = { ui.span(
			"Deletes the selected directories with their ignored files. Keeps commits"
				.. (if deleteBranches then ", and branches that aren't merged." else " and branches."), "muted") } }))
		table.insert(buttons, button("confirm", if picked == 0 then "Select worktrees"
			else "Delete " .. tostring(picked) .. (if measured then " · " .. size(total) else ""), "confirm=" .. request.id, {
			variant = "danger", disabled = picked == 0,
		}))
	end
	table.insert(body, ui.node("row", { key = "buttons", gap = "sm", justify = "end", wrap = true }, buttons))
	return ui.card("Clean up merged worktrees", body, { key = "confirmation", role = "overseer.confirmation", tone = "accent", icon = "trash" })
end

local function confirmationNode(request, deleteBranches)
	if request.kind == "cleanup" then return cleanupNode(request, deleteBranches) end
	local changed = request.changes ~= nil and request.changes.total > 0
	local copy = CONFIRMATIONS[if request.kind == "delete" and not changed then "delete-running" else request.kind]
	local detail = if deleteBranches and copy.detailDeleteBranches then copy.detailDeleteBranches else copy.detail
	local body = {}
	if copy.subject then
		-- "Repository: `name`": what the choice applies to, named like code.
		table.insert(body, ui.node("row", { key = "name", role = "overseer.subjectRow", gap = "xs" }, {
			ui.node("text", { key = "label", basis = "content", spans = { ui.span(copy.subject .. ":", "muted") } }),
			ui.node("text", { key = "value", role = "overseer.subject", spans = { ui.span(request.label, "mono") }, truncate = "end" }),
		}))
	else
		table.insert(body, ui.node("text", { key = "name", spans = { ui.span(request.label, "strong") } }))
	end
	if not copy.hidePath then
		table.insert(body, ui.node("text", { key = "path", spans = { ui.span(request.path, "path") }, truncate = "middle" }))
	end
	if copy.lead then table.insert(body, ui.node("text", { key = "lead", spans = { ui.span(copy.lead) } })) end
	if copy.points then
		local points = {}
		for index, point in ipairs(copy.points) do
			table.insert(points, ui.node("text", { key = "p" .. tostring(index), role = "overseer.point", spans = { ui.span(point) } }))
		end
		table.insert(body, ui.node("col", { key = "points", role = "overseer.points", gap = "xs" }, points))
	end
	if changed then table.insert(body, changeList(request.changes)) end
	if request.programs and #request.programs > 0 then table.insert(body, programList(request.programs)) end
	if request.children then
		local rows = {}
		for index, child in ipairs(request.children) do
			local spans = { ui.span(child.label) }
			if child.dirty then
				table.insert(spans, ui.span("  ✱ uncommitted, kept", "warning"))
			elseif child.status_unknown then
				table.insert(spans, ui.span("  Unknown; checked before deletion", "muted"))
			end
			table.insert(rows, ui.node("text", { key = "s" .. tostring(index), spans = spans, wrap = "none", truncate = "end" }))
		end
		table.insert(body, ui.node("col", { key = "family", role = "overseer.family", gap = "xs" }, {
			ui.node("text", { key = "summary", spans = { ui.span(plural(#request.children, "sub-worktree"), "strong") } }),
			ui.node("scroll", { key = "list", max = { h = "12lines" } }, rows),
		}))
	end
	table.insert(body, ui.node("text", {
		key = "detail", role = if copy.points then "overseer.footnote" else nil, spans = { ui.span(detail, "muted") },
	}))
	local buttons = { button("cancel", "Cancel", "cancel=" .. request.id, { variant = "quiet", title = copy.keep }) }
	table.insert(buttons, button("confirm", copy.confirm, "confirm=" .. request.id, {
		variant = copy.variant, busy = request.checking == true, title = "Confirm " .. request.label,
	}))
	if copy.confirmAll then
		table.insert(buttons, button("confirm-all", copy.confirmAll .. " " .. tostring(#request.children + 1), "confirm-all=" .. request.id, {
			variant = "danger", title = "Delete " .. request.label .. " and its sub-worktrees",
		}))
	end
	table.insert(body, ui.node("row", { key = "buttons", gap = "sm", justify = "end", wrap = true }, buttons))
	return ui.card(copy.title, body, { key = "confirmation", role = "overseer.confirmation", tone = copy.tone, icon = copy.icon })
end

-- What's folded away still says how its agents are: the state that most needs
-- you, beside the name.
local function foldedMark(folded, agent)
	local status = folded and AGENT_STATUS[agent]
	return if status then ui.el("div", { key = "status", role = status.role, title = status.title }) else nil
end

local function projectNode(model, project, grouped)
	local collapsed = model.collapsed and model.collapsed[project.id]
	local menu = { { id = "add-worktree", label = "Add existing worktree…", icon = "folder-plus" } }
	if not project.host then
		table.insert(menu, { id = "cleanup", label = "Clean up merged worktrees…", icon = "trash" })
		table.insert(menu, { id = "settings", label = "Project settings…", icon = "gear" })
	end
	if project.coordinationKnown then
		table.insert(menu, if project.coordination
			then { id = "coordination-off", label = "Turn off agent coordination", icon = "message" }
			else { id = "coordination-on", label = "Turn on agent coordination…", icon = "message" })
	end
	table.insert(menu, "-")
	for _, choice in Sort.MODES do
		table.insert(menu, { id = choice.id, label = choice.label, icon = if project.sort == choice.mode then "check" else nil })
	end
	table.insert(menu, "-")
	table.insert(menu, { id = "choose-group", label = "Move to group…", icon = "folder" })
	table.insert(menu, { id = "remove-project", label = "Remove project…", icon = "folder-minus" })
	local children = {
		ui.node("row", {
			key = "header", role = "overseer.projectHeader",
			actions = { menu = menu },
		}, {
			ui.node("row", {
				key = "collapse", role = "overseer.projectToggle",
				title = (if collapsed then "Expand " else "Collapse ") .. project.name .. "\n" .. project.path,
				aria = (if collapsed then "Expand " else "Collapse ") .. project.name,
				actions = { click = "collapse=" .. project.id },
			}, {
				ui.node("icon", { key = "chev", name = if collapsed then "chev-r" else "chev" }),
				text("name", project.name, "overseer.projectName"),
			}),
			badge("count", tostring(project.total), "muted", plural(project.total, "worktree")),
			ui.node("row", { key = "spacer", grow = 1 }, {}),
			if project.host then ui.node("badge", {
				key = "host", text = project.host .. (if project.offline then " · Offline" else ""),
				tone = if project.offline then "warning" else "neutral",
				title = if project.offline then "Not connected to " .. project.host .. ": this is how it was. Click to connect."
					else "On " .. project.host .. ", over SSH",
				actions = if project.offline then { click = "connect=" .. project.id } else nil,
			}) else button("create", "", "create=" .. project.id, {
				icon = "plus", variant = "quiet", size = "sm", title = "New worktree from " .. project.base,
			}),
		}),
	}
	-- After the count. Inserted, as a nil among the children would end them there.
	local mark = foldedMark(collapsed, project.agent)
	if mark then table.insert(children[1].c, 3, mark) end
	if project.error then
		table.insert(children, ui.card("Couldn't list worktrees", {
			ui.node("text", { key = "message", spans = { ui.span(project.error, "mono") }, wrap = "char" }),
			ui.node("row", { key = "buttons", justify = "end" }, {
				button("retry", "Retry", "refresh", { icon = "refresh", size = "sm" }),
			}),
		}, { key = "error", tone = "error", icon = "warn" }))
	end
	if project.loading and #(project.worktrees or {}) == 0 then
		table.insert(children, ui.node("shimmer", { key = "loading", role = "overseer.loading", text = "Loading worktrees…" }))
	end
	if not collapsed then
		for _, worktree in ipairs(project.worktrees or {}) do
			if worktree.gone then
				table.insert(children, goneNode(worktree, model.activePath))
			else
				local node = worktreeNode(worktree, model.activePath)
				-- Sub-worktrees hang under their parent's group, not inside it, so
				-- the parent's highlight and hover stay its own. The two sit in one
				-- lineage so the tree lines can run from the parent's dot to each child.
				-- Folding never hides the sub-worktree you're in.
				local nested = {}
				for _, child in ipairs(worktree.children or {}) do
					if not worktree.folded or child.path == model.activePath then
						table.insert(nested, worktreeNode(child, model.activePath))
					end
				end
				if #nested > 0 then
					table.insert(children, ui.node("col", { key = "t" .. safeKey(worktree.path), role = "overseer.lineage" }, {
						node,
						ui.node("col", { key = "c", role = "overseer.children" }, nested),
					}))
				else
					table.insert(children, node)
				end
			end
		end
		if not project.loading and not project.error and not project.offline
			and #(project.worktrees or {}) == 0 and project.hiddenIced == 0 then
			table.insert(children, ui.node("empty", {
				key = "empty", variant = "inline", icon = "branch", text = "No worktrees here yet",
			}, {
				button("add-worktree", "Add existing…", "add-worktree=" .. project.id, { variant = "quiet", size = "sm" }),
			}))
		end
	end
	return ui.node("col", {
		key = "p" .. safeKey(project.id), role = "overseer.project",
		-- Takes a project or group dragged here from another container.
		drop = if grouped then "drop-project" else nil,
	}, children)
end

local function groupNode(model, group)
	local key = "g" .. safeKey(group.name)
	local children = {
		-- The space above a group takes what goes there, not in the group.
		ui.el("div", { key = "above", role = "overseer.groupAbove", drop = "drop-above" }),
		ui.node("row", {
			key = "header", role = "overseer.groupHeader", drop = "drop-group",
			actions = { menu = {
				{ id = "rename-group", label = "Rename group…", icon = "pen" },
				{ id = "ungroup", label = "Ungroup", icon = "folder-minus" },
			} },
		}, {
			ui.node("row", {
				key = "fold", role = "overseer.groupToggle",
				title = (if group.folded then "Expand " else "Collapse ") .. group.name,
				aria = (if group.folded then "Expand " else "Collapse ") .. group.name,
				actions = { click = "fold-group=" .. key },
			}, {
				ui.node("icon", { key = "chev", name = if group.folded then "chev-r" else "chev" }),
				text("name", group.name, "overseer.projectName"),
			}),
			badge("count", tostring(#group.projects), "muted", plural(#group.projects, "project")),
			foldedMark(group.folded, group.agent),
		}),
	}
	if not group.folded then
		local projects = {}
		for _, project in group.projects do table.insert(projects, projectNode(model, project, true)) end
		-- Even a lone one can be dragged out.
		table.insert(children, ui.node("col", { key = "projects", role = "overseer.groupProjects", drag = "move-item" }, projects))
	end
	return ui.node("col", { key = key, role = "overseer.group", mark = if group.folded then "folded" else nil }, children)
end

local function awakeButton(awake)
	local mode = awake and awake.mode or "off"
	local active = awake ~= nil and awake.active == true
	local err = awake and awake.error
	local role = if active then "overseer.awakeButtonActive"
		elseif mode == "auto" then "overseer.awakeButtonArmed"
		else "overseer.awakeButton"
	local title
	if err then
		title = "Keep Mac awake: failed (" .. err .. ")\nClick to retry or turn off · Right-click for modes"
	elseif mode == "on" then
		title = "Keep Mac awake: On\nPreventing sleep (lid-closed awake while plugged in).\nClick to turn off · Right-click for modes"
	elseif mode == "auto" and active then
		title = "Keep Mac awake: While agents work (active)\nKeeping Mac awake for a working agent.\nClick to turn off · Right-click for modes"
	elseif mode == "auto" then
		title = "Keep Mac awake: While agents work (idle)\nWill keep Mac awake whenever an agent works.\nClick to turn off · Right-click for modes"
	else
		title = "Keep Mac awake: Off\nClick to stay awake (lid-closed awake while plugged in).\nRight-click for modes"
	end
	local status = if mode == "on" then "On"
		elseif mode == "auto" and active then "While agents work, active"
		elseif mode == "auto" then "While agents work, idle"
		else "Off"
	return ui.button("", {
		key = "awake", role = role, on = active, title = title,
		aria = "Keep Mac awake: " .. status,
		actions = {
			click = "toggle-awake",
			menu = {
				{ id = "awake-on", label = "Keep awake: On", icon = if mode == "on" then "check" else nil },
				{ id = "awake-auto", label = "Keep awake: While agents work", icon = if mode == "auto" then "check" else nil },
				{ id = "awake-off", label = "Keep awake: Off", icon = if mode == "off" then "check" else nil },
			},
		},
	})
end

function View.render(model)
	local header = {
		ui.node("text", { key = "title", role = "overseer.heading", text = "Projects" }),
		-- Overseer's own cog (styles.css, icons.css), not Tern's gear, whose hole sits low.
		button("settings", "", "settings", { role = "overseer.settingsButton", variant = "quiet", size = "sm", title = "Overseer Settings" }),
	}
	table.insert(header, ui.node("row", { key = "spacer", grow = 1 }, {}))
	table.insert(header, ui.node("buttons", { key = "actions", variant = "toolbar", size = "sm", label = "Projects" }, {
		button("add", "", "add", { icon = "folder-plus", title = "Add an existing Git repository" }),
		button("refresh", "", "refresh", {
			icon = "refresh", busy = model.refreshing == true,
			title = if model.refreshing then "Refreshing…" else "Refresh worktrees and sessions",
		}),
		awakeButton(model.awake),
		-- Hidden while the Ice Box is turned off in Settings.
		if model.iceboxEnabled ~= false then button("icebox", "", "toggle-icebox", {
			role = if model.showIcebox then "overseer.iceboxButtonActive" else "overseer.iceboxButton",
			on = model.showIcebox == true,
			title = if model.showIcebox then "Hide Ice Box worktrees" else "Show Ice Box worktrees",
			aria = if model.showIcebox then "Hide Ice Box worktrees" else "Show Ice Box worktrees",
		}) else nil,
	}))
	local children = {
		ui.node("row", { key = "header", role = "overseer.header" }, header),
	}
	if model.confirmation then
		table.insert(children, confirmationNode(model.confirmation, model.deleteBranches))
	end
	-- A toast with a button. A new key is a new toast; Tern shows it on its first draw.
	if model.notice then
		local notice = model.notice
		table.insert(children, ui.node("toast", {
			key = "notice" .. tostring(notice.n), text = notice.text, sub = notice.sub, tone = notice.tone,
			action = notice.action, label = notice.label,
		}))
	end
	if #model.items == 0 then
		table.insert(children, ui.node("empty", {
			key = "empty", icon = "folder-plus", title = "Your repositories, in one place.",
			text = "Add a project to create worktrees and see their Tern tabs. Worktrees made elsewhere stay as they are and aren't listed.",
		}, {
			button("add", "Add your first project", "add", { variant = "primary", icon = "folder-plus" }),
		}))
	end
	-- Tern moves a dragged project or group itself and reports only where it was
	-- let go. Within its `drag` container it can only change places, so each run
	-- of groups, and of projects in none, is a container of its own: a project
	-- can then land in any group, and a group between any projects.
	local grouped = false
	for _, item in model.items do grouped = grouped or item.name ~= nil end
	local runs = {}
	for _, item in model.items do
		local ofGroups = item.name ~= nil
		local run = runs[#runs]
		if not run or run.ofGroups ~= ofGroups then
			run = { ofGroups = ofGroups, nodes = {} }
			table.insert(runs, run)
		end
		table.insert(run.nodes, if ofGroups then groupNode(model, item) else projectNode(model, item.projects[1], grouped))
	end
	for index, run in runs do
		table.insert(children, ui.node("col", {
			key = "run" .. tostring(index), role = if run.ofGroups then "overseer.groups" else "overseer.projects",
			drag = if grouped or #run.nodes > 1 then "move-item" else nil,
		}, run.nodes))
	end
	-- The rest of the panel takes a project out of its group. Its place in the
	-- group closes as it leaves, so what's below moves up from under the pointer.
	if grouped then
		-- Not a `col`: Tern hides an empty one.
		table.insert(children, ui.el("div", { key = "rest", role = "overseer.rest", drop = "drop-last" }))
	end
	return ui.node("col", { key = "overseer", role = "overseer.navigator" }, children)
end

-- The operation log, newest first, for its glimpse. Entries are oplog lines:
-- { at, op, event, project?, branch?, path?, detail?, seconds?, warnings? }.
local TROUBLE = { failed = true, ["needs-you"] = true, undeliverable = true, unreadable = true }

-- Local time: the clock for today's entries, the date too for older ones.
local function logTime(at)
	local epoch = Ended.epoch(at)
	if not epoch then return tostring(at or "") end
	return os.date(if os.date("%Y-%m-%d", epoch) == os.date("%Y-%m-%d") then "%H:%M:%S" else "%b %d %H:%M", epoch)
end

function View.operationLog(entries)
	local rows = {}
	for index, entry in entries do
		local event = tostring(entry.event or "")
		local what = tostring(entry.op or "") .. " " .. event
		local warnings = tonumber(entry.warnings)
		local trouble = TROUBLE[event] or (warnings or 0) > 0
		local where = {}
		if entry.project then table.insert(where, tostring(entry.project)) end
		if entry.branch then
			table.insert(where, tostring(entry.branch))
		elseif entry.path then
			table.insert(where, (string.match(tostring(entry.path), "([^/]+)/?$")))
		end
		local detail = {}
		if warnings then table.insert(detail, plural(warnings, "warning")) end
		if entry.detail then table.insert(detail, tostring(entry.detail)) end
		if tonumber(entry.seconds) then table.insert(detail, "took " .. tostring(entry.seconds) .. " s") end
		local title = { what, tostring(entry.at or "") }
		if entry.path then table.insert(title, tostring(entry.path)) end
		if entry.detail then table.insert(title, tostring(entry.detail)) end
		-- Where it happened leads the detail, muted: Tern's table hides whole
		-- columns rather than cut them, and a branch column pushed the detail out.
		local said = { ui.span(table.concat(where, " · "), "muted") }
		if #detail > 0 then
			if #where > 0 then table.insert(said, " — ") end
			table.insert(said, table.concat(detail, " · "))
		end
		table.insert(rows, {
			id = tostring(index),
			cells = {
				ui.span(logTime(entry.at), "muted"),
				if trouble then { text = what, dot = "error" } else what,
				said,
			},
			title = table.concat(title, "\n"),
		})
	end
	-- The role sets the text in the UI face (styles.css), as in the panel.
	return ui.node("col", { key = "log", role = "overseer.operationLog" }, {
		ui.table({
			{ id = "at", head = "Time", mono = true, priority = 3 },
			{ id = "what", head = "Operation", priority = 2 },
			{ id = "detail", head = "Detail", priority = 1, grow = 1 },
		}, rows, { empty = "Nothing logged yet." }),
	})
end

return View
