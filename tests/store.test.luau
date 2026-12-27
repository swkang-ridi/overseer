-- The panel's order of projects (store.luau).
local stub = require("./stub")
local Store = require("./store")

local function start(...)
	stub.reset()
	local all = {}
	for _, id in { ... } do table.insert(all, { id = id, name = id, sort = "recent" }) end
	stub.tern.kv.set("projects", all)
	stub.writes = 0
end
local function order()
	local ids = {}
	for _, project in Store.projects() do
		assert(project.sort == "recent", "a moved project keeps its settings")
		table.insert(ids, project.id)
	end
	return table.concat(ids, " ")
end
local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %q, want %q", what, tostring(got), tostring(want))) end
end

start("a", "b", "c")
equal(Store.moveProject("a", 2), true, "moved down")
equal(order(), "b c a", "first to last")
Store.moveProject("a", 0)
equal(order(), "a b c", "last to first")
Store.moveProject("a", 1)
equal(order(), "b a c", "one down")

-- Let go where it was, or gone meanwhile: nothing is written.
start("a", "b", "c")
equal(Store.moveProject("b", 1), false, "same place")
equal(Store.moveProject("gone", 0), false, "unknown project")
equal(stub.writes, 0, "writes")

-- A project removed in another window during the drag leaves a place past the end.
Store.moveProject("a", 9)
equal(order(), "b c a", "past the end")
