-- The conversation of an agent another machine's Orca runs, in a tab here: what
-- it said last, and a reply to it. One tab for all of them; the next agent you
-- open takes it over. Orca can't put its running terminal in Tern (orca.luau).
local budget = require("./budget")
local Fork = require("./fork")
local Orca = require("./orca")
local Store = require("./store")

local M = {}

-- kv `conversation`: { pane, project, path, agent }, so the tab goes on after a
-- reload. `path` is the worktree's, `agent` orca.luau's.
local KEY = "conversation"
local LIMIT = 60
-- A message longer than this is cut.
local MESSAGE_MAX = 20000
local LATEST = "Latest reply"
-- How often the shown conversation is read again.
local EVERY_MS = 10000

local report, redraw
function M.init(window)
	report, redraw = window.report, window.redraw
end

local function cut(text)
	if #text <= MESSAGE_MAX then return text end
	-- Not inside a character.
	local at = MESSAGE_MAX
	while at > 0 and (string.byte(text, at + 1) or 0) // 64 == 2 do at -= 1 end
	return string.sub(text, 1, at) .. "…\n\n*Cut here. Open it in Orca for the rest.*"
end

-- `answer`: the result of `orca agent read --json`, as Markdown, oldest first.
-- The agent's last words get a heading, for the tab to open at.
function M.markdown(answer, worktree)
	local who = if type(answer.agent) == "string" and answer.agent ~= ""
		then string.upper(string.sub(answer.agent, 1, 1)) .. string.sub(answer.agent, 2) else "Agent"
	local entries, last = {}, nil
	for _, entry in (if type(answer.entries) == "table" then answer.entries else {}) do
		local text = if type(entry.text) == "string" then string.match(entry.text, "^%s*(.-)%s*$") else ""
		local tools = {}
		for _, tool in (if type(entry.tools) == "table" then entry.tools else {}) do
			if type(tool.name) == "string" then table.insert(tools, tool.name) end
		end
		if text ~= "" or #tools > 0 then
			table.insert(entries, { user = entry.role == "user", text = text, tools = tools })
			if text ~= "" and entry.role ~= "user" then last = #entries end
		end
	end
	local lines = { "`" .. worktree .. "`" }
	if answer.limited == true then table.insert(lines, "*Only the newest messages. Open it in Orca for the rest.*") end
	local speaker, used = nil, {}
	local function flush()
		if #used > 0 then table.insert(lines, "*Used " .. table.concat(used, ", ") .. "*") end
		used = {}
	end
	for index, entry in entries do
		if entry.user ~= speaker or entry.text ~= "" then flush() end
		if index == last then
			table.insert(lines, "## " .. LATEST)
		elseif entry.user ~= speaker then
			table.insert(lines, "---\n\n**" .. (if entry.user then "You" else who) .. "**")
		end
		speaker = entry.user
		if entry.text ~= "" then table.insert(lines, cut(entry.text)) end
		for _, tool in entry.tools do
			if used[#used] ~= tool then table.insert(used, tool) end
		end
	end
	flush()
	if #entries == 0 then table.insert(lines, "Nothing said yet.") end
	if answer.state == "working" then table.insert(lines, "*Working…*") end
	return table.concat(lines, "\n\n")
end

local function dock()
	local function button(act, label, icon, variant)
		return tern.ui.button(label, { key = act, icon = icon, variant = variant, size = "sm", actions = { click = act } })
	end
	return tern.ui.node("row", { gap = "sm" }, {
		button("talk-reply", "Reply…", "message", "primary"),
		button("talk-fork", "Continue in Tern", "terminal", "quiet"),
		button("talk-orca", "Open in Orca", "open", "quiet"),
		button("talk-refresh", "Refresh", "refresh", "quiet"),
	})
end

-- The panel is a canvas named Projects; no conversation may pass for it.
local function title(agent)
	local name = "Orca · " .. agent.name
	if utf8.len(name) and utf8.len(name) > 80 then name = string.sub(name, 1, utf8.offset(name, 80) - 1) .. "…" end
	return name
end

local function current(cx)
	local record = tern.kv.get(KEY)
	if type(record) ~= "table" or type(record.agent) ~= "table" then return nil end
	if not cx.session:pane(record.pane) then tern.kv.set(KEY, nil); return nil end
	return record
end

-- Scrolls to the last reply. The text just set shows a moment later, and until
-- then there's no such heading.
local function toLatest(pane, tries)
	budget.later("latest reply", 150, function(cx)
		if not cx or not cx.canvas:get(pane) then return end
		local ok, found = pcall(function() return cx.canvas:reveal(pane, { heading = LATEST }) end)
		if ok and not found and tries > 1 then toLatest(pane, tries - 1) end
	end)
end

local shownText, readAt, reading = nil, 0, false

-- Reads the conversation into its tab; `opening` also scrolls to the last reply.
local function read(cx, record, opening)
	local project = Store.projectById(record.project)
	if not project then return end
	reading, readAt = true, tern.now()
	Orca.read(project, record.agent, record.path, LIMIT, function(answer, err, nextCx)
		reading = false
		if not nextCx then return end
		local now = current(nextCx)
		if not now or now.agent.key ~= record.agent.key then return end
		-- A failed refresh leaves what's there.
		if not answer and not opening then return end
		local text = if answer then M.markdown(answer, string.match(record.path, "([^/]+)$") or record.path)
			else "Couldn't read this conversation.\n\n```text\n" .. tostring(err) .. "\n```"
		if text == shownText then return end
		shownText = text
		nextCx.canvas:set(record.pane, { md = text })
		if not answer then return end
		if opening then toLatest(record.pane, 6) end
		Orca.see(record.agent.key)
		redraw(nextCx)
	end)
end

-- Shows the conversation of `agent`, in the worktree at `path`, in a tab of the
-- shown session.
function M.open(cx, project, agent, path)
	local record = current(cx)
	if record then
		local tab, session = cx.session:tab_of(record.pane), nil
		for _, info in cx.session:tabs() do
			if info.id == tab then session = info.session end
		end
		if tostring(session) ~= tostring(cx.sessions:current().id) then
			cx.layout:close(record.pane)
			record = nil
		end
	end
	local about = "What an agent that Orca runs on another machine said. Read-only, except Reply…, which sends it your message."
	shownText = nil
	local pane = record and record.pane
	if pane then
		cx.canvas:set(pane, { title = title(agent), md = "Reading the conversation…" })
		cx.layout:focus(pane)
	else
		local err
		pane, err = cx.canvas:open({ title = title(agent), about = about, md = "Reading the conversation…", dock = dock(), how = "tab" })
		if not pane then report(cx, err or "Couldn't open a tab.", "Conversation"); return end
	end
	record = { pane = pane, project = project.id, path = path, agent = agent }
	tern.kv.set(KEY, record)
	read(cx, record, true)
end

-- Keeps the conversation up to date while its tab is shown. From the tick.
function M.pump(cx, shownTab)
	if reading and tern.now() - readAt < 30000 or tern.now() - readAt < EVERY_MS then return end
	local record = current(cx)
	if record and shownTab and cx.session:tab_of(record.pane) == shownTab then read(cx, record) end
end

local function reply(cx, record, project)
	cx:prompt({ icon = "message", action = "send", placeholder = "Reply to " .. record.agent.name }):next(function(text, _err, nextCx)
		if not nextCx or type(text) ~= "string" or not string.find(text, "%S") then return end
		Orca.send(project, record.agent, text, function(ok, err, sentCx)
			if not sentCx then return end
			if not ok then report(sentCx, err, "Reply not sent"); return end
			sentCx:toast("info", "Reply sent")
			read(sentCx, record)
		end)
	end)
end

-- A click on the tab's buttons.
function M.action(cx, act)
	local record = current(cx)
	local project = record and Store.projectById(record.project)
	if not project then report(cx, "Open the agent again from Projects.", "Conversation"); return end
	if act == "talk-reply" then reply(cx, record, project)
	elseif act == "talk-refresh" then read(cx, record)
	elseif act == "talk-fork" then
		if not Fork.known(record.agent) then report(cx, "Tern has no block for this agent.", "Can't continue here"); return end
		Fork.open(cx, project, record.agent, record.path, function(nextCx, why)
			report(nextCx, why or "It's still at work. Try once it's done.", "Can't continue here")
		end)
	elseif act == "talk-orca" then
		Orca.show(project, record.agent, function(nextCx, err)
			if err then report(nextCx or cx, err, "Orca didn't show it") end
		end)
	end
end

return M
