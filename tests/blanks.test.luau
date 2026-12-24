-- Which canvas panes are empty, and when one counts as lost (blanks.check).
local stub = require("./stub")
local Blanks = require("./blanks")

-- A window with canvases 1 and 2 beside terminal 3; `filled` maps a pane to its owner.
local function window(filled)
	local list = {}
	for pane, owner in filled do table.insert(list, { pane = pane, owner = owner }) end
	return {
		canvas = { list = function() return list end },
		session = { panes = function()
			return { { pane = 1, block = "tern.canvas" }, { pane = 2, block = "tern.canvas" }, { pane = 3 } }
		end },
	}
end

local function check(at, filled, loading, first, second)
	stub.now = at
	local gotLoading, empty = Blanks.check(window(filled))
	assert(gotLoading == loading, "loading at " .. at)
	assert(empty[1] == first and empty[2] == second and empty[3] == nil, "empty at " .. at)
end

check(0, {}, true, false, false)
check(1000, { [2] = "overseer" }, true, false, nil)
-- Lost after 5 s, though a canvas without an owner is listed again.
check(5000, { [1] = "", [2] = "overseer" }, false, true, nil)
-- One that empties later gets its own 5 s.
check(6000, { [1] = "overseer" }, true, nil, false)
check(10999, { [1] = "overseer" }, true, nil, false)
check(11000, { [1] = "overseer" }, false, nil, true)
-- And again after it filled in between.
check(12000, { [1] = "overseer", [2] = "overseer" }, false, nil, nil)
check(13000, { [1] = "overseer" }, true, nil, false)

print("blanks: ok")
