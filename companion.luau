-- Another plugin's panel docked right under the Projects panel, which moves
-- with it. A block that joins a tab in the same callback as the switch is in
-- place in the tab's first frame. The other plugin only hears of the switch
-- after that frame, so on its own its panel slides in at every switch.
local M = {}

-- Only panels that follow you between tabs themselves: anything else docked
-- there belongs to its tab.
local OWNERS = { ["usage-panel"] = true }

-- The split with `pane` as its whole top part.
local function splitUnder(tree, pane)
	if tree.pane then return nil end
	if tree.split == "down" and tree[1].pane == pane then return tree end
	return splitUnder(tree[1], pane) or splitUnder(tree[2], pane)
end

-- What's docked under `pane` in `tab`: { pane, ratio }, or nil.
function M.under(cx, tab, pane)
	local layout = cx.session:layout(tab)
	local split = layout and splitUnder(layout.root, pane)
	local below = split and split[2].pane
	if not below then return nil end
	for _, canvas in cx.canvas:list() do
		if canvas.pane == below and OWNERS[canvas.owner] then return { pane = below, ratio = split.ratio } end
	end
	return nil
end

-- Docks what `under` returned under `pane` in `tab`, at the same height.
function M.dock(cx, tab, pane, companion)
	cx.layout:move_to_tab(companion.pane, tab, { focus = false })
	cx.layout:move(companion.pane, pane, "down", { focus = false })
	local layout = cx.session:layout(tab)
	local split = layout and splitUnder(layout.root, pane)
	if split then cx.layout:set_ratio(tab, split.id, companion.ratio) end
end

return M
