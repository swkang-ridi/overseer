-- The other open pull requests of a worktree. Its row shows the one of the
-- branch checked out there; work that moves from branch to branch in one
-- worktree leaves more behind, and then their count shows instead, which lists
-- them all on a click.
local M = {}

-- {[path] = {pull request, …}} for `entry`, a project's cache: your open pull
-- requests (`entry.mine`, newest first) from a worktree's branch or one that
-- was checked out there (`entry.visited`), but the one its row shows. A branch
-- another listed worktree has checked out is that row's.
function M.others(entry)
	local mine, found = entry.mine or {}, {}
	if #mine == 0 then return found end
	local home = {}
	for _, tree in entry.worktrees do
		if tree.branch and not tree.is_main then home[tree.branch] = tree.path end
	end
	for _, tree in entry.worktrees do
		if not tree.is_main then
			local shown = tree.branch and entry.prs and entry.prs[tree.branch]
			local visited = entry.visited and entry.visited[tree.path] or {}
			for _, pr in mine do
				local at = home[pr.branch]
				if at == tree.path or (not at and visited[pr.branch]) then
					if not shown or shown.number ~= pr.number then
						found[tree.path] = found[tree.path] or {}
						table.insert(found[tree.path], pr)
					end
				end
			end
		end
	end
	return found
end

-- The rows of the list a click on the count opens, under the branch each pull
-- request goes into: the shown one, if any, then the others. A long title cuts
-- off what follows it, so the state comes first.
function M.items(entry, worktree)
	local shown = worktree.branch and entry.prs and entry.prs[worktree.branch]
	local prs = table.clone(M.others(entry)[worktree.path] or {})
	if shown then table.insert(prs, 1, shown) end
	local bases, groups = {}, {}
	for _, pr in prs do
		if not groups[pr.base] then
			groups[pr.base] = {}
			table.insert(bases, pr.base)
		end
		table.insert(groups[pr.base], {
			label = "#" .. tostring(pr.number) .. " " .. string.upper(string.sub(pr.state, 1, 1)) .. string.sub(pr.state, 2) .. " · " .. pr.title,
			detail = pr.branch, group = "Into " .. pr.base, current = pr == shown, url = pr.url,
		})
	end
	local items = {}
	for _, base in bases do table.move(groups[base], 1, #groups[base], #items + 1, items) end
	return items
end

return M
