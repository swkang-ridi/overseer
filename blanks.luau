-- Canvas panes with nothing in them. When a window starts, Tern puts its saved
-- panes back first and fills the canvases a moment later; until then
-- `cx.canvas:list()` leaves them out. When the session daemon comes back after
-- it died, a canvas it lost stays empty for good, with no owner, and the others
-- may come back showing something older than what was last drawn.
local M = {}

-- A canvas still empty after this long isn't coming back.
local WAIT_MS = 5000
-- Pane -> when it was first seen empty.
local since = {}

-- Returns whether some canvas may still fill, and every empty one: {[pane]: lost}.
function M.check(cx)
	local filled = {}
	for _, canvas in cx.canvas:list() do
		if canvas.owner ~= "" then filled[canvas.pane] = true end
	end
	local now, seen, loading, empty = tern.now(), {}, false, {}
	for _, pane in cx.session:panes() do
		if pane.block == "tern.canvas" and not filled[pane.pane] then
			local from = since[pane.pane] or now
			seen[pane.pane] = from
			empty[pane.pane] = now - from >= WAIT_MS
			loading = loading or not empty[pane.pane]
		end
	end
	since = seen
	return loading, empty
end

return M
