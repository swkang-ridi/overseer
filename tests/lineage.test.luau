-- Sub-worktrees stay under a parent that changes branch.
local stub = require("./stub")
local Lineage = require("./lineage")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what, tostring(got), tostring(want))) end
end

local function trees(list)
	local result = { { path = "/repo", branch = "main", is_main = true } }
	for path, branch in list do table.insert(result, { path = path, branch = branch or nil }) end
	return result
end

local drawn = 0
local entry = { parents = { ["fix/a"] = "task", ["fix/b"] = "task", old = "gone" } }
local project = { id = "p", name = "repo" }
local function listing(list)
	stub.sets = {}
	entry.listed = trees(list)
	Lineage.follow(project, entry, function() drawn += 1 end)
	table.sort(stub.sets)
	return table.concat(stub.sets, " ")
end

equal(listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = "task" }), "", "in place")
local writes = stub.writes
equal(listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = "task" }), "", "in place again")
equal(stub.writes, writes, "nothing to remember, nothing written")
equal(listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = false }), "", "a detached parent, as in a rebase")

-- Both children go along, one write after the other.
stub.hold = true
equal(listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = "next" }), "", "asked")
equal(#stub.held, 1, "one write at a time")
listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = "next" })
equal(#stub.held, 1, "a listing meanwhile starts no second")
stub.hold = false
stub.held[1]()
table.sort(stub.sets)
equal(table.concat(stub.sets, " "), "fix/a=next fix/b=next", "both moved")
equal(entry.parents["fix/a"], "next", "in the panel at once")
equal(drawn, 2, "drawn")

-- And back.
listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = "next" })
equal(listing({ ["/a"] = "fix/a", ["/b"] = "fix/b", ["/t"] = "task" }), "fix/a=task fix/b=task", "back again")

-- A write that failed is tried after the next listing.
listing({ ["/a"] = "fix/a", ["/t"] = "task" })
stub.fail = true
listing({ ["/a"] = "fix/a", ["/t"] = "next" })
equal(entry.parents["fix/a"], "task", "not saved")
stub.fail = false
equal(listing({ ["/a"] = "fix/a", ["/t"] = "next" }), "fix/a=next", "tried again")

-- Where a link stays as it is.
listing({ ["/a"] = "fix/a", ["/t"] = "next" })
equal(listing({ ["/a"] = "fix/a", ["/t"] = "other", ["/u"] = "next" }), "", "the branch is out elsewhere")
equal(listing({ ["/a"] = "fix/a", ["/t"] = "other" }), "", "that worktree went")
entry.parents = { ["fix/a"] = "task" }
listing({ ["/a"] = "fix/a", ["/t"] = "task" })
equal(listing({ ["/t"] = "fix/a" }), "", "never its own parent")
print("lineage: ok")
