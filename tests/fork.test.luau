-- Going on with another machine's agents in Tern: which ones, with what command,
-- and never two copies from two clicks.
local stub = require("./stub")
local Fork = require("./fork")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what, tostring(got), tostring(want))) end
end

local ID = "cd9796b8-ecad-4052-b7db-328e72a93d55"
for state, want in { working = false, waiting = false, done = true } do
	equal(Fork.can({ kind = "claude", state = state }), want, state)
end
equal(Fork.can({ kind = "codex" }), true, "seen already")
equal(Fork.can({ kind = "aider" }), false, "no block for it")
equal(Fork.can({}), false, "an agent Orca doesn't name")

equal(Fork.id("/home/me/.claude/projects/-w/" .. ID .. ".jsonl\n"), ID, "claude")
equal(Fork.id("/home/me/.codex/sessions/2026/12/07/rollout-2026-12-07T00-38-59-" .. ID .. ".jsonl"), ID, "codex")
equal(Fork.id("/home/me/.omp/agent/sessions/-w/2026-11-18T12-57-27-535Z_" .. ID .. ".jsonl"), ID, "omp")
equal(Fork.id(""), nil, "none")
equal(Fork.id("/w/$(reboot).jsonl"), nil, "never shell text")
assert(string.find(Fork.command("codex", ID), "acp codex --fork " .. ID, 1, true))

stub.now = 0
local panes, focused, commands, closed = {}, nil, {}, {}
local cx = {
	toast = function() end,
	sessions = { current = function() return { id = 7 } end },
	session = { pane = function(_, pane) return panes[pane] end },
	layout = { focus = function(_, pane) focused = pane end, close = function(_, pane) table.insert(closed, pane) end },
	hosts = { terminal = function(_, _host, options)
		table.insert(commands, options.cwd .. ": " .. options.command)
		panes[#commands] = {}
		return #commands
	end },
}
stub.cx = cx
Fork.init({ report = function(_, text) error(text) end, inSession = function(_, _project, _path, fn) fn(cx, "shell") end })
local agent = { key = "a", kind = "omp", at = 100 }
local why
local function open()
	why = "opened"
	Fork.open(cx, {}, agent, "ssh://me@devbox/work/a", function(_, reason) why = reason end)
end

stub.file, stub.busy = "/s/x_" .. ID .. ".jsonl", true
open()
equal(why, nil, "at work after all")
equal(#commands, 0, "no copy of one at work")
stub.busy, stub.hold = false, true
open()
open()
equal(#stub.held, 1, "a double click asks once")
stub.hold = false
stub.held[1]()
equal(commands[1], "/work/a: omp --fork=" .. ID, "in its directory")
equal(closed[1], "shell", "a new session's empty shell goes")
open()
equal(#commands, 1, "a second click")
equal(focused, 1, "shows the open copy")
agent.at = 200
open()
equal(#commands, 2, "the original has gone on since")
panes[2] = nil
open()
equal(#commands, 3, "the copy was closed")
local copy = Fork.closed(3)
equal(copy.path, "ssh://me@devbox/work/a", "whose copy closed")
equal(copy.from, 7, "where you came from")
equal(Fork.closed(3), nil, "once")
stub.file, agent.at = "", 300
open()
equal(why, "Its conversation isn't on that machine.", "nothing to copy")
