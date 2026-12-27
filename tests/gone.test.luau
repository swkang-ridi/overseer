-- Which sessions of worktrees removed outside Overseer close by themselves.
local stub = require("./stub")
local Gone = require("./gone")

local PATH = "/repo.fix"
local cache, closed, exists, shown, locked, screen
stub.tern.fs = { exists = function() return exists end }

local function shell(change)
	local pane = { pane = 1, tab = 1, kind = "terminal", at_prompt = true }
	for key, value in change or {} do pane[key] = value end
	return pane
end

local function sweep(at, panes)
	stub.now = at
	Gone.sweep({
		sessions = {
			list = function() return { { id = 5, host = 0, locked = locked }, { id = 6, host = 0 } } end,
			current = function() return { id = shown } end,
		},
		session = {
			tabs = function() return { { id = 1, session = 5 }, { id = 2, session = 6 } } end,
			panes = function() return panes end,
			read = function() return screen end,
		},
	})
end

local function reset()
	stub.reset()
	cache = { repo = { gone = { [PATH] = true } } }
	closed, exists, shown, locked = 0, false, 6, false
	screen = { lines = { "➜  ~" }, more = 0, surface = false }
	stub.tern.kv.set("sessions", { [PATH] = { id = 5, host = 0, project = "repo" } })
	Gone.init({ cache = cache, redraw = function() end, close = function(_cx, path)
		assert(path == PATH, "closes the gone worktree's session")
		closed += 1
		return true
	end })
	-- Forgets what an earlier case saw.
	sweep(0, {})
end

-- Whether the session closes when it holds `panes` for a minute.
local function closes(what, want, panes, setup)
	reset()
	if setup then setup() end
	for at = 0, 60000, 5000 do sweep(at, panes) end
	assert((closed == 1) == want and closed <= 1, what)
	assert((cache.repo.gone[PATH] == nil) == want, what .. ": row")
end

closes("an empty shell", true, { shell() })
closes("a prompt of two lines", true, { shell() }, function() screen.lines = { "", "~", "❯" } end)
closes("output from before the window restarted", false, { shell() }, function() screen.lines = { "➜  ~ claude", "Done.", "➜  ~" } end)
closes("more above what was read", false, { shell() }, function() screen.more = 40 end)
closes("a screen Tern hasn't loaded", false, { shell() }, function() screen.lines = {} end)
closes("a pane that can't be read", false, { shell() }, function() screen = nil end)
closes("two of them", true, { shell(), shell({ pane = 2 }) })
closes("another session's agent doesn't matter", true, { shell(), { pane = 9, tab = 2, kind = "agent" } })
closes("an agent", false, { { pane = 1, tab = 1, kind = "agent", at_prompt = true } })
closes("an agent beside a shell", false, { { pane = 2, tab = 1, kind = "agent" }, shell() })
closes("a shell beside an agent", false, { shell(), { pane = 2, tab = 1, kind = "agent" } })
closes("an agent CLI that ended", false, { shell({ last = { line = "claude", status = 0, took_ms = 9 } }) })
closes("a running program", false, { shell({ running = { line = "make", ms = 9 } }) })
closes("a shell that says nothing about its prompt", false, { { pane = 1, tab = 1, kind = "terminal" } })
closes("a file", false, { shell(), { pane = 2, tab = 1, kind = "file" } })
closes("no pane to look at", false, {})
closes("the session you're in", false, { shell() }, function() shown = 5 end)
closes("a locked one", false, { shell() }, function() locked = true end)
closes("a worktree that's back", false, { shell() }, function() exists = true end)

-- A restored shell whose agent starts again a moment later.
reset()
sweep(0, { shell() })
sweep(25000, { shell() })
sweep(29000, { shell({ running = { line = "claude", ms = 1 } }) })
sweep(31000, { shell() })
assert(closed == 0, "the wait starts over")
sweep(61000, { shell() })
assert(closed == 1, "closes 30 s after it was last in use")

-- A window that's starting doesn't list its sessions yet.
stub.now = 0
assert(not Gone.closed(PATH, false), "missing at the start")
stub.now = 15000
assert(not Gone.closed(PATH, true), "listed after all")
stub.now = 40000
assert(not Gone.closed(PATH, false), "the wait starts over")
stub.now = 69999
assert(not Gone.closed(PATH, false), "not yet")
assert(not Gone.closed("/other", false), "each on its own")
stub.now = 70000
assert(Gone.closed(PATH, false), "closed after 30 s")
assert(not Gone.closed(PATH, false), "forgotten once told")

print("gone: ok")
