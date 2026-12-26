-- Which worktrees the panel lists (managed.luau). test_luau.py runs this beside
-- a copy of managed.luau whose `tern` and `./oplog` are the stubs below.
local stub = require("./stub")
local Managed = require("./managed")

local PROJECT = { id = "/repo/.git", name = "repo" }

local function tree(branch, path, isMain)
	return { branch = branch, path = path or "/wt/" .. tostring(branch), is_main = isMain == true }
end
local MAIN = tree("main", "/repo", true)

local function shown(trees, parents, projects, recent)
	local names = {}
	for _, found in Managed.select(PROJECT, projects or { PROJECT }, trees, parents or {}, recent) do
		table.insert(names, found.branch or found.path)
	end
	return table.concat(names, " ")
end
local function created(branch, status)
	Managed.finish({ x = { job = { kind = "create", project = PROJECT.id, branch = branch }, status = status or 0 } })
end

local failures = 0
local function test(name, run)
	stub.reset()
	local ok, err = pcall(run)
	if not ok then
		failures += 1
		print("FAIL " .. name .. ": " .. tostring(err))
	end
end
local function equal(got, want)
	if got ~= want then error(string.format("got %q, want %q", tostring(got), tostring(want)), 2) end
end

test("lists only what Overseer created", function()
	created("mine")
	equal(shown({ MAIN, tree("mine"), tree("outside") }), "mine")
end)

test("a creation the listing was too early for shows in the next one", function()
	created("mine")
	equal(shown({ MAIN }), "")
	equal(shown({ MAIN, tree("mine") }), "mine")
end)

test("a failed creation shows when its worktree exists, and is forgotten when it doesn't", function()
	created("half", 1)
	equal(shown({ MAIN, tree("half") }), "half")
	created("nothing", 1)
	equal(shown({ MAIN, tree("half") }), "half")
	-- Made by hand later, under the same name.
	equal(shown({ MAIN, tree("half"), tree("nothing") }), "half")
end)

test("a worktree stays listed when its branch changes", function()
	created("mine")
	shown({ MAIN, tree("mine", "/wt/a") })
	equal(shown({ MAIN, tree("renamed", "/wt/a") }), "renamed")
	equal(shown({ MAIN, tree(nil, "/wt/a") }), "/wt/a")
end)

test("a removed worktree's path isn't remembered", function()
	created("mine")
	shown({ MAIN, tree("mine", "/wt/a") })
	equal(shown({ MAIN }), "")
	equal(shown({ MAIN, tree("other", "/wt/a") }), "")
end)

test("sub-worktrees show under a listed worktree, and only there", function()
	created("task")
	local trees = { MAIN, tree("task"), tree("child"), tree("grandchild"), tree("outside"), tree("theirs") }
	equal(shown(trees, { child = "task", grandchild = "child", theirs = "outside" }), "task child grandchild")
	-- Still listed once it's top level.
	equal(shown(trees, {}), "task child grandchild")
end)

test("a cycle of sub-worktree links ends", function()
	equal(shown({ MAIN, tree("a"), tree("b") }, { a = "b", b = "a" }), "")
end)

test("the first run finds earlier creations in the operation log, newest entry first", function()
	stub.log = {
		{ op = "remove", event = "finished", project = "repo", branch = "gone" },
		{ op = "create", event = "finished", project = "repo", branch = "gone" },
		{ op = "create", event = "finished", project = "repo", branch = "old" },
		{ op = "create", event = "failed", project = "repo", branch = "broken" },
		{ op = "create", event = "finished", project = "elsewhere", branch = "theirs" },
	}
	local trees = { MAIN, tree("old"), tree("gone"), tree("broken"), tree("theirs") }
	equal(shown(trees), "old")
	-- Once only.
	stub.log = { { op = "create", event = "finished", project = "repo", branch = "gone" } }
	equal(shown(trees), "old")
end)

test("the log can't tell two projects of one name apart, so neither imports", function()
	stub.log = { { op = "create", event = "finished", project = "repo", branch = "old" } }
	equal(shown({ MAIN, tree("old") }, {}, { PROJECT, { id = "/other/.git", name = "repo" } }), "")
end)

test("a worktree made elsewhere stays listed once added", function()
	local trees = { MAIN, tree("mine"), tree("outside") }
	created("mine")
	equal(shown(trees), "mine")
	Managed.show(PROJECT.id, "/wt/outside", true)
	equal(shown(trees), "mine outside")
	equal(shown(trees), "mine outside")
end)

test("adding before the first listing keeps the import from the log", function()
	stub.log = { { op = "create", event = "finished", project = "repo", branch = "old" } }
	Managed.show(PROJECT.id, "/wt/outside", true)
	equal(shown({ MAIN, tree("old"), tree("outside") }), "old outside")
end)

test("a removed worktree stays out, though a listed one owns it, until it's added again", function()
	local trees, parents = { MAIN, tree("task"), tree("child") }, { child = "task" }
	created("task")
	equal(shown(trees, parents), "task child")
	Managed.show(PROJECT.id, "/wt/child", false)
	equal(shown(trees, parents), "task")
	equal(shown(trees, parents), "task")
	Managed.show(PROJECT.id, "/wt/child", true)
	equal(shown(trees, parents), "task child")
end)

test("removing the owner leaves its sub-worktrees listed", function()
	local trees, parents = { MAIN, tree("task"), tree("child") }, { child = "task" }
	created("task")
	shown(trees, parents)
	Managed.show(PROJECT.id, "/wt/task", false)
	equal(shown(trees, parents), "child")
end)

test("a new worktree at a removed one's path shows", function()
	created("mine")
	shown({ MAIN, tree("mine", "/wt/a") })
	Managed.show(PROJECT.id, "/wt/a", false)
	equal(shown({ MAIN, tree("mine", "/wt/a") }), "")
	-- Deleted and created again, with and without a listing in between.
	created("again")
	equal(shown({ MAIN, tree("again", "/wt/a") }), "again")
	Managed.show(PROJECT.id, "/wt/a", false)
	shown({ MAIN })
	created("later")
	equal(shown({ MAIN, tree("later", "/wt/a") }), "later")
end)

test("a listing that changes nothing writes nothing", function()
	created("mine")
	shown({ MAIN, tree("mine") })
	local writes = stub.writes
	shown({ MAIN, tree("mine") })
	equal(stub.writes, writes)
end)

test("a recent handoff shows only while it's recent, and not once taken out", function()
	local trees, recent = { MAIN, tree("mine"), tree("handoff") }, { ["/wt/handoff"] = true, ["/repo"] = true }
	created("mine")
	equal(shown(trees, {}, nil, recent), "mine handoff")
	equal(shown(trees, {}, nil, {}), "mine")
	Managed.show(PROJECT.id, "/wt/handoff", false)
	equal(shown(trees, {}, nil, recent), "mine")
	Managed.show(PROJECT.id, "/wt/handoff", true)
	equal(shown(trees, {}, nil, {}), "mine handoff")
end)

if failures > 0 then error(failures .. " failed") end
print("managed: ok")
