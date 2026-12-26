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
Orca.attach(item, found["ssh://me@devbox/work/asking"], { waiting = 4, working = 1 }, {})
equal(#item.tabs, 2, "tabs")
equal(#tabs, 1, "the session's own list is untouched")
equal(item.agent, "waiting", "the row's state")
equal(item.only, nil, "a row of its own beside others")
item = { tabs = {} }
Orca.attach(item, found["ssh://me@devbox/work/new"], { waiting = 4 }, {})
equal(item.only.name, "Task new", "alone, it is the worktree's row")
equal(item.agentName, "Task new", "and its name")

-- `Done` goes once you read the conversation here, and comes back with a newer end.
local function doneAfter(seenAt)
	item = { tabs = {} }
	Orca.attach(item, found["ssh://me@devbox/work/unread"], { done = 2 }, { ["id-unread"] = seenAt })
	return item.agent
end
equal(doneAfter(nil), "done", "not read")
equal(doneAfter(NOW), nil, "read after it finished")
equal(doneAfter(NOW - 3 * HOUR), "done", "read before it finished")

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
equal(stub.runs[1], "/bin/orca worktree ps --limit 500 --environment devbox --json", "command")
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

-- Opening one in Orca: a terminal by its handle, a chat by its worktree.
local function show(path, key, answer)
	stub.runs, stub.answer = {}, answer
	local failure
	Orca.show(project, Orca.find(found, path, key), function(_cx, why) failure = why end)
	return failure
end
equal(show("ssh://me@devbox/work/new", nil, { ok = true, result = { focus = { navigated = true } } }), nil, "shown")
equal(stub.runs[1], "/bin/orca terminal switch --terminal term_new --environment devbox --json", "by path")
equal(stub.runs[2], "/usr/bin/open -a Orca", "Orca comes to the front")
show(nil, "id-chat", { ok = true, result = { activated = true } })
equal(stub.runs[1], "/bin/orca worktree activate --worktree identity:chat --environment devbox --json", "a chat, by key")
assert(show(nil, "id-new", { ok = true, result = { focus = { navigated = false } } }), "no window took it")
equal(Orca.find(found, nil, "id-gone"), nil, "no longer listed")
equal(select(2, Orca.find(found, nil, "id-old")), "ssh://me@devbox/work/old", "its worktree")

-- Whether it's at work now, for a copy of it.
local function busy(answer)
	stub.runs, stub.answer = {}, answer
	local got
	Orca.busy(project, Orca.find(found, nil, "id-new"), function(value) got = value end)
	return got
end
equal(busy({ ok = true, result = { places = { { state = "working" } } } }), true, "at work")
equal(stub.runs[1], "/bin/orca agent show id-new --environment devbox --json", "asks")
equal(busy({ ok = true, result = { places = { { state = "blocked" } } } }), true, "waiting for you")
equal(busy({ ok = true, result = { places = { { state = "done" } } } }), false, "finished")
equal(busy({ ok = false, error = {} }), false, "Orca can't say")

-- Replying goes to a terminal as typed text, to a chat as a message.
local function send(key, answer)
	stub.runs, stub.answer = {}, answer
	local sent, why
	Orca.send(project, Orca.find(found, nil, key), "go -on", function(ok, failure) sent, why = ok, failure end)
	return sent, why
end
equal(send("id-new", { ok = true, result = {} }), true, "sent")
equal(stub.runs[1], "/bin/orca terminal send --terminal term_new --text go -on --enter --environment devbox --json", "to a terminal")
send("id-chat", { ok = true, result = {} })
equal(stub.runs[1], "/bin/orca agent send --id id-chat --text go -on --environment devbox --json", "to a chat")
local sent, why = send("id-new", { ok = false, error = { code = "agent_prompt_blocked", message = "blocked" } })
equal(sent, false, "refused")
assert(string.find(why, "permission"), "says what to do")

-- Orca cuts long messages; Claude's record on the machine has them whole. The
-- stub answers both commands with one table, so `complete` gets its lines here.
local CUT = "\n… (truncated)"
local function said(role, text)
	return { role = role, text = text }
end
local function line(name, ...)
	local content = {}
	for _, text in { ... } do table.insert(content, { type = "text", text = text }) end
	stub.lines[name] = { message = { content = content } }
	return name
end
local entries = {
	said("user", "The brief" .. CUT), said("assistant", "Short."), said("assistant", "Result: B" .. CUT), said("assistant", "Lost" .. CUT),
}
Orca.complete(entries, line("one", "Short.", "Result: A wins") .. "\nbroken\n" .. line("two", "Result: B wins by 2%\n\n| a | b |\n"))
equal(entries[1].text, "The brief" .. CUT, "yours stays as Orca gives it")
equal(entries[2].text, "Short.", "a short one")
equal(entries[3].text, "Result: B wins by 2%\n\n| a | b |", "a cut one, whole")
equal(entries[4].text, "Lost" .. CUT, "one the record doesn't have")

-- Known ones come back without reading the record again.
stub.runs, stub.answer = {}, { ok = true, result = { agent = "claude", entries = { said("assistant", "Result: B" .. CUT) } } }
Orca.read(project, { id = "id-new" }, "ssh://me@devbox/work/new", 60, function(result) got = result end)
equal(got.entries[1].text, "Result: B wins by 2%\n\n| a | b |", "from memory")
equal(#stub.runs, 1, "one command")
equal(stub.runs[1], "/bin/orca agent read id-new --limit 60 --environment devbox --json", "the read")
-- A new cut one asks for the record; another agent's has none to ask for.
stub.runs, stub.answer = {}, { ok = true, result = { agent = "claude", entries = { said("assistant", "New" .. CUT) } } }
pcall(Orca.read, project, { id = "id-new" }, "ssh://me@devbox/work/new", 60, function() end)
equal(#stub.runs, 2, "the record too")
assert(string.find(stub.runs[2], "me@devbox", 1, true) and string.find(stub.runs[2], "'/work/new'", 1, true), "on that machine, by path")
stub.runs, stub.answer = {}, { ok = true, result = { agent = "codex", entries = { said("assistant", "Other" .. CUT) } } }
Orca.read(project, { id = "id-new" }, "ssh://me@devbox/work/new", 60, function() end)
equal(#stub.runs, 1, "not for another agent")
