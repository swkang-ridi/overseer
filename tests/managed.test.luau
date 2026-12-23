-- Which worktrees the panel lists (managed.luau). test_luau.py runs this beside
-- a copy of managed.luau whose `tern` and `./oplog` are the stubs below.
local stub = require("./stub")
local Managed = require("./managed")

local PROJECT = { id = "/repo/.git", name = "repo" }

local function tree(branch, path, isMain)
	return { branch = branch, path = path or "/wt/" .. tostring(branch), is_main = isMain == true }
end
local MAIN = tree("main", "/repo", true)

local function shown(trees, parents, projects)
	local names = {}
	for _, found in Managed.select(PROJECT, projects or { PROJECT }, trees, parents or {}) do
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

test("a listing that changes nothing writes nothing", function()
	created("mine")
	shown({ MAIN, tree("mine") })
	local writes = stub.writes
	shown({ MAIN, tree("mine") })
	equal(stub.writes, writes)
end)

if failures > 0 then error(failures .. " failed") end
print("managed: ok")
