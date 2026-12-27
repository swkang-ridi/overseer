-- The panel's projects: their order and their groups.
local stub = require("./stub")
local Store = require("./store")
local Groups = require("./groups")

-- "x:a x:b c": projects a and b in group x, then c in none.
local function start(text)
	stub.reset()
	local all = {}
	for word in string.gmatch(text, "%S+") do
		local group, id = string.match(word, "^(.+):(.+)$")
		table.insert(all, { id = id or word, name = id or word, group = group, sort = "recent" })
	end
	stub.tern.kv.set("projects", all)
	stub.writes = 0
end
local function order()
	local words = {}
	for _, project in Store.projects() do
		assert(project.sort == "recent", "a moved project keeps its settings")
		table.insert(words, (if project.group then project.group .. ":" else "") .. project.id)
	end
	return table.concat(words, " ")
end
local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %q, want %q", what, tostring(got), tostring(want))) end
end

-- Without groups, only the order.
start("a b c")
equal(Groups.place("a", nil, 2), true, "moved down")
equal(order(), "b c a", "first to last")
Groups.place("a", nil, 0)
equal(order(), "a b c", "last to first")
-- Let go where it was, or gone meanwhile: nothing is written.
stub.writes = 0
equal(Groups.place("b", nil, 1), false, "same place")
equal(Groups.place("gone", nil, 0), false, "unknown project")
equal(Groups.place("gone", "x"), false, "unknown project, new group")
equal(stub.writes, 0, "writes")
-- A project removed in another window during the drag leaves a place past the end.
Groups.place("a", nil, 9)
equal(order(), "b c a", "past the end")

-- Into groups and out of them.
start("a b c")
Groups.place("b", "x")
equal(order(), "x:b a c", "a new group goes above the projects in none")
Groups.place("c", "x")
equal(order(), "x:b x:c a", "last in its group")
Groups.place("c", "x", 0)
equal(order(), "x:c x:b a", "within its group")
Groups.place("a", "y")
equal(order(), "x:c x:b y:a", "a second group")
Groups.place("a", nil)
equal(order(), "x:c x:b a", "a group ends with its last project")

-- Dropped beside another project.
start("x:a x:b y:c d e")
equal(Groups.beside("d", "a", true), true, "dropped")
equal(order(), "x:a x:d x:b y:c e", "after one in a group")
Groups.beside("a", "e", false)
equal(order(), "x:d x:b y:c a e", "before one in none")
Groups.beside("d", "b", true)
equal(order(), "x:b x:d y:c a e", "after a later one of the same group")
equal(Groups.beside("d", "d", true), false, "on itself")
equal(Groups.beside("d", "gone", true), false, "beside one that's gone")

-- Groups themselves.
start("x:a y:b y:c z:d e")
equal(Groups.move("x", 2), true, "moved a group")
equal(order(), "y:b y:c z:d x:a e", "last of the groups")
equal(Groups.move("x", 2), false, "same place")
equal(Groups.move("gone", 0), false, "unknown group")
Groups.ungroup("y")
equal(order(), "z:d x:a b c e", "its projects stay, on top of those in none")

-- An added or restored project may stand between a group's.
start("x:a b x:c")
local groups, loose = Groups.split(Store.projects())
equal(#groups, 1, "one group")
equal(#groups[1].projects, 2, "with both")
equal(#loose, 1, "one in none")

-- Names, and what's folded.
start("x:a y:b c")
Groups.toggle("x")
equal(Groups.folded().x, true, "folded")
local ok, err = Groups.rename("x", "y")
equal(ok, false, "a name that's taken")
assert(err, "says why")
equal(order(), "x:a y:b c", "and nothing changes")
equal(Groups.rename("x", "w=1.0"), true, "renamed")
equal(order(), "w=1.0:a y:b c", "in place")
equal(Groups.folded()["w=1.0"], true, "still folded")
equal(Groups.folded().x, nil, "the old name is forgotten")
Groups.ungroup("w=1.0")
equal(next(Groups.folded()), nil, "a group that's gone leaves nothing behind")
Groups.place("a", "w=1.0")
equal(Groups.folded()["w=1.0"], nil, "a new one with its name starts open")
Groups.toggle("y")
Groups.toggle("y")
equal(Groups.folded().y, nil, "open again")
print("groups: ok")
