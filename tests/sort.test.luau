-- The orders of a project's worktrees (sort.luau).
local Sort = require("./sort")

local function row(branch, agent, ...)
	local tabs = {}
	for _, at in { ... } do table.insert(tabs, { at = at }) end
	table.insert(tabs, {})
	return { path = "/wt/" .. branch, branch = branch, agent = agent, tabs = tabs }
end
local function paths(byName)
	local result = {}
	for name, value in byName do result["/wt/" .. name] = if type(value) == "string" then "/wt/" .. value else value end
	return result
end
local function order(items, mode, owners, created)
	local names = {}
	for _, item in Sort.order(items, paths(owners or {}), mode, created and paths(created)) do
		table.insert(names, item.displayName or item.branch or item.path)
	end
	return table.concat(names, " ")
end
local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %q, want %q", what, got, want)) end
end

-- By name: what the row shows, whatever its case.
local renamed, detached = row("zz"), row("detached")
renamed.displayName, detached.branch = "Backend", nil
local items = { row("api"), row("docs"), renamed, detached, row("Zoo") }
equal(order(items, nil), "/wt/detached api Backend docs Zoo", "by name")
equal(order(items, "status"), "/wt/detached api Backend docs Zoo", "an order this version doesn't have")
local handoff = row("zzz")
handoff.only = { name = "Compare runs" }
equal(order({ row("api"), handoff, row("docs") }, nil), "api zzz docs", "a handoff by its agent's title")
equal(items[3].displayName, "Backend", "the listing itself is untouched")

-- By newest; without a time, by name at the end.
items = { row("a"), row("b"), row("c"), row("d") }
equal(order(items, "created", nil, { b = 100, c = 300 }), "c b a d", "by newest")
equal(order(items, "created"), "a b c d", "before the times are read")

-- By last activity.
items = { row("a"), row("b", nil, 100, 300), row("c", "working"), row("d", "done", 200), row("e", "waiting"), row("f") }
equal(order(items, "recent"), "c e b d a f", "by last activity")

-- The primary checkout stays on top.
local main = row("main")
main.is_main = true
equal(order({ row("a"), main, row("b", "working") }, "recent"), "main b a", "primary checkout by activity")
equal(order({ row("a"), main }, nil), "main a", "primary checkout by name")

-- A quiet owner comes up with its sub-worktree's activity, not with its age.
local family, owners = { row("idle", nil, 500), row("owner", nil, 10), row("child1", nil, 20), row("child2", "waiting") },
	{ child1 = "owner", child2 = "owner" }
equal(order(family, "recent", owners), "child2 owner idle child1", "family by activity")
equal(order(family, "created", owners, { idle = 5, owner = 1, child1 = 9 }), "child1 idle owner child2", "family by newest")
equal(order(family, "recent", { child2 = "not listed" }), "child2 idle child1 owner", "an owner that isn't listed")
