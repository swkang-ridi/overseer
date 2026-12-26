-- The order of a project's worktrees, picked on its menu (the project's `sort`
-- record; none: by name). Only the worktrees move: a session's place in its
-- worktree doesn't change.
local M = {}

M.MODES = {
	{ id = "sort-name", label = "Sort by name" },
	{ id = "sort-created", mode = "created", label = "Sort by newest" },
	{ id = "sort-recent", mode = "recent", label = "Sort by last activity" },
}

-- Returns `items` (worktree rows, in listing order) in the order of `mode`.
-- `created` ({[path] = seconds}) is when each was made; one without a time goes
-- last. `ownerOf` ({[path] = owner's path}): activity in a sub-worktree counts
-- for its owner too.
function M.order(items, ownerOf, mode, created)
	local keys = {}
	for index, item in items do
		local at = 0
		if mode == "created" then
			at = created and created[item.path] or 0
		elseif mode == "recent" then
			-- An agent at work, or asking, is active now.
			if item.agent == "working" or item.agent == "waiting" then at = math.huge end
			for _, tab in item.tabs do at = math.max(at, tab.at or 0) end
		end
		keys[item.path] = {
			index = index, main = item.is_main == true, at = at,
			name = string.lower(item.displayName or (item.only and item.only.name) or item.branch or item.path),
		}
	end
	if mode == "recent" then
		local own = {}
		for path, key in keys do own[path] = key.at end
		for path, owner in ownerOf do
			if keys[owner] then keys[owner].at = math.max(keys[owner].at, own[path] or 0) end
		end
	end
	local sorted = table.clone(items)
	table.sort(sorted, function(left, right)
		local a, b = keys[left.path], keys[right.path]
		if a.main ~= b.main then return a.main end
		if a.at ~= b.at then return a.at > b.at end
		if a.name ~= b.name then return a.name < b.name end
		return a.index < b.index
	end)
	return sorted
end

return M
