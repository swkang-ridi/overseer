-- Agents another machine's Orca runs: which are recent, what state they show,
-- and how one is opened.
local stub = require("./stub")
local Orca = require("./orca")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what, tostring(got), tostring(want))) end
end

local NOW, HOUR = 1800000000, 3600
local function worktree(name, state, hoursAgo, more)
	local agent = {
		address = "term_" .. name, orcaSessionId = "id-" .. name, conversationName = "Task " .. name, state = state,
		stateStartedAt = (NOW - hoursAgo * HOUR) * 1000 + 555,
	}
	for key, value in more or {} do agent[key] = value end
	return { path = "/work/" .. name, unread = false, address = { worktree = "identity:" .. name }, agents = { agent } }
end

local unread = worktree("unread", "done", 2)
unread.unread = true
local found = Orca.parse({ worktrees = {
	worktree("working", "working", 100), worktree("asking", "blocked", 100), worktree("new", "done", 71), worktree("old", "done", 73),
	unread, worktree("chat", "done", 1, { address = "chat:1" }), { path = "/work/none", agents = {} }, { path = "/work/bare" },
} }, "me@devbox", NOW)

local function agent(name)
	return found["ssh://me@devbox/work/" .. name].agents[1]
end
for name, want in { working = true, asking = true, new = true, old = false, unread = true, chat = true } do
	equal(found["ssh://me@devbox/work/" .. name].recent, want, name .. " is recent")
	equal(Orca.recent(found)["ssh://me@devbox/work/" .. name], if want then true else nil, name .. " is listed")
end
equal(found["ssh://me@devbox/work/none"], nil, "a worktree without agents")
equal(found["ssh://me@devbox/work/bare"], nil, "a worktree without an agent list")
equal(agent("working").state, "working", "working")
equal(agent("working").at, nil, "one at work hasn't finished")
equal(agent("asking").state, "waiting", "blocked waits for you")
equal(agent("new").state, nil, "a finished one you've seen")
equal(agent("new").at, NOW - 71 * HOUR, "when it finished")
equal(agent("unread").state, "done", "a finished one you haven't")
equal(agent("new").name, "Task new", "name")
equal(next(Orca.recent(nil)), nil, "nothing read yet")

-- The worktree's own tabs stay, and the most urgent state counts.
local tabs = { { pane = 1 } }
local item = { tabs = tabs, agent = "working" }
Orca.attach(item, found["ssh://me@devbox/work/asking"], { waiting = 4, working = 1 })
equal(#item.tabs, 2, "tabs")
equal(#tabs, 1, "the session's own list is untouched")
equal(item.agent, "waiting", "the row's state")
equal(item.only, nil, "a row of its own beside others")
item = { tabs = {} }
Orca.attach(item, found["ssh://me@devbox/work/new"], { waiting = 4 })
equal(item.only.name, "Task new", "alone, it is the worktree's row")

-- Listing: no Orca, a host it doesn't know, and a real failure.
local project = { host = { name = "me@devbox" } }
local got, err
local function list()
	got, err = nil, "unanswered"
	Orca.list(project, function(result, failure) got, err = result, failure end)
end
stub.orca = false
list()
equal(err, nil, "without Orca")
stub.orca = true
stub.answer = { ok = false, error = { code = "invalid_argument", message = "Unknown Orca server" } }
list()
equal(err, nil, "a host Orca doesn't know")
equal(stub.runs[1], "/bin/orca worktree ps --environment devbox --limit 500 --json", "command")
stub.answer = { ok = false, error = { code = "runtime_unavailable", message = "Tunnel down" } }
list()
equal(err, "Tunnel down", "an unreachable Orca")
stub.answer = "not json"
list()
equal(err, "Orca gave no answer", "garbage")
stub.answer = { ok = true, result = { worktrees = { worktree("a", "working", 0) } } }
list()
equal(err, nil, "an answer")
assert(got["ssh://me@devbox/work/a"])

-- Opening: a terminal by its handle, a chat by its worktree.
local function show(path, key, answer)
	stub.runs, stub.answer = {}, answer
	local failure
	Orca.show(project, found, path, key, function(_cx, why) failure = why end)
	return failure
end
equal(show("ssh://me@devbox/work/new", nil, { ok = true, result = { focus = { navigated = true } } }), nil, "shown")
equal(stub.runs[1], "/bin/orca terminal switch --terminal term_new --environment devbox --json", "by path")
equal(stub.runs[2], "/usr/bin/open -a Orca", "Orca comes to the front")
show(nil, "id-chat", { ok = true, result = { activated = true } })
equal(stub.runs[1], "/bin/orca worktree activate --worktree identity:chat --environment devbox --json", "a chat, by key")
assert(show(nil, "id-new", { ok = true, result = { focus = { navigated = false } } }), "no window took it")
assert(show(nil, "id-gone", {}), "no longer listed")
equal(#stub.runs, 0, "nothing runs for one that's gone")
