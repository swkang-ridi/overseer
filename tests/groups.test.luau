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
-- From `from`, does `edit`, and expects `want`; nothing is written for no change.
local function case(what, from, edit, want)
	start(from)
	local moved = edit()
	equal(order(), want, what)
	if moved ~= nil then equal(moved, from ~= want, what .. ": returned") end
	if from == want then equal(stub.writes, 0, what .. ": writes") end
end
local function within(what, to) return function() return Groups.within(what, to) end end
local function drop(what, at) return function() return Groups.drop(what, at) end end
local function join(id, name) return function() return Groups.join(id, name) end end
local function P(id, after) return { project = id, after = after } end
local function G(name, above) return { group = name, above = above } end

-- Within one container.
case("first to last", "a b c", within(P("a"), 2), "b c a")
case("last to first", "a b c", within(P("c"), 0), "c a b")
case("same place", "a b c", within(P("b"), 1), "a b c")
case("unknown project", "a b c", within(P("gone"), 0), "a b c")
case("past the end, one was removed meanwhile", "a b c", within(P("a"), 9), "b c a")
case("in its group", "a x:b x:c d", within(P("c"), 0), "a x:c x:b d")
case("in its run of projects", "a x:b c d e", within(P("e"), 0), "a x:b e c d")
case("a group in its run of groups", "a x:b y:c y:d e", within(G("y"), 0), "a y:c y:d x:b e")

-- A project let go elsewhere.
case("below one in a group", "x:a x:b c", drop(P("c"), P("a", true)), "x:a x:c x:b")
case("above one in none", "x:a x:b c d", drop(P("a"), P("d", false)), "x:b c a d")
case("below one in none", "a x:b c", drop(P("a"), P("c", true)), "x:b c a")
case("on a header: first in the group", "x:a x:b c", drop(P("c"), G("x")), "x:c x:a x:b")
case("on its own header", "x:a x:b", drop(P("b"), G("x")), "x:b x:a")
case("above a group", "x:a x:b c", drop(P("c"), G("x", true)), "c x:a x:b")
case("between two groups", "x:a y:b y:c", drop(P("c"), G("y", true)), "x:a c y:b")
case("below everything", "x:a x:b c", drop(P("a")), "x:b c a")
case("the last of its group, on its header", "x:a b", drop(P("a"), G("x")), "x:a b")
case("the last of its group, above it", "x:a b", drop(P("a"), G("x", true)), "a b")
case("beside one that's gone", "x:a b", drop(P("b"), P("gone")), "x:a b")

-- A group let go elsewhere.
case("a lone group between projects", "x:a x:b c d", drop(G("x"), P("c", true)), "c x:a x:b d")
case("a lone group below projects", "x:a c d", drop(G("x"), P("d", true)), "c d x:a")
case("a group above a project", "c d x:a", drop(G("x"), P("c", false)), "x:a c d")
case("a group below everything", "x:a y:b c", drop(G("x")), "y:b c x:a")
case("onto a group further down", "x:a c y:b y:d", drop(G("x"), P("b", false)), "c y:b y:d x:a")
case("onto a group further up", "x:a c y:b y:d", drop(G("y"), G("x")), "y:b y:d x:a c")
case("above one further up", "x:a c y:b", drop(G("y"), G("x", true)), "y:b x:a c")
case("onto itself", "x:a c", drop(G("x"), P("a")), "x:a c")
case("unknown group", "x:a c", drop(G("gone"), P("c")), "x:a c")

-- From the menu.
case("a new group stands where the project was", "a b c", join("b", "x"), "a x:b c")
case("last in a group", "x:a b c", join("c", "x"), "x:a x:c b")
case("from one group to another", "x:a y:b y:c", join("b", "x"), "x:a x:b y:c")
case("the last one of a group", "x:a b y:c", join("a", "y"), "b y:c y:a")
case("a new group out of another", "x:a x:b c", join("a", "y"), "x:b y:a c")
case("its own group", "x:a x:b", join("a", "x"), "x:a x:b")
case("no group", "x:a x:b c", join("a"), "x:b a c")
case("no group, in none", "x:a c", join("c"), "x:a c")
case("ungrouped in place", "a x:b x:c d", function() Groups.ungroup("x") end, "a b c d")
-- An added or restored project may stand between a group's.
case("a group's projects come together", "x:a b x:c d", within(P("d"), 0), "x:a x:c d b")

-- Names, and what's folded.
start("a x:b y:c")
Groups.toggle("x")
equal(Groups.folded().x, true, "folded")
local ok, err = Groups.rename("x", "y")
equal(ok, false, "a name that's taken")
assert(err, "says why")
equal(order(), "a x:b y:c", "and nothing changes")
equal(Groups.rename("x", "w=1.0"), true, "renamed")
equal(order(), "a w=1.0:b y:c", "in place")
equal(Groups.folded()["w=1.0"], true, "still folded")
equal(Groups.folded().x, nil, "the old name is forgotten")
Groups.ungroup("w=1.0")
equal(next(Groups.folded()), nil, "a group that's gone leaves nothing behind")
Groups.join("b", "w=1.0")
equal(Groups.folded()["w=1.0"], nil, "a new one with its name starts open")
print("groups: ok")
