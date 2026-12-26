-- Keeps sub-worktrees under their parent when the parent changes branch. A link
-- (`overseer-parent`) names the parent's branch, so it would end there.
--
-- kv `parent-homes`: {[projectId]: {[parent branch]: path}}, the worktree each
-- linked branch was last checked out in.
local wt = require("./worktrunk")
local oplog = require("./oplog")

local M = {}
local KEY = "parent-homes"

-- The homes to remember, and the links to move ({[child branch]: new parent
-- branch}): those whose parent branch no worktree has out any more, while the
-- one that had it is on another branch. `parents` holds the links, child branch
-- -> parent branch, and `trees` Git's whole listing.
function M.check(parents, trees, homes)
	local byBranch, byPath = {}, {}
	for _, tree in trees do
		byPath[tree.path] = tree
		if tree.branch then byBranch[tree.branch] = tree end
	end
	local kept, moves = {}, {}
	for child, parent in parents do
		-- Links outlive their worktrees; those of gone ones don't matter.
		if not byBranch[child] then continue end
		local home = if byBranch[parent] then byBranch[parent].path else homes[parent]
		local tree = home and byPath[home]
		if not tree or tree.is_main then continue end
		kept[parent] = home
		-- Detached, as in a rebase: it may well come back.
		if tree.branch and tree.branch ~= parent and tree.branch ~= child then moves[child] = tree.branch end
	end
	return kept, moves
end

-- One at a time: parallel writes fail on Git's config lock. One that fails is
-- found again after the next listing.
local function save(project, entry, queue, redraw)
	local move = table.remove(queue)
	if not move then entry.relinking = nil; return end
	wt.set_var(project, move.child, wt.PARENT_KEY, move.parent, function(ok, err, cx)
		if ok then
			if entry.parents then entry.parents[move.child] = move.parent end
			oplog.write("info", { op = "link", event = "moved", project = project.name, branch = move.child,
				detail = "its parent's worktree went from " .. move.from .. " to " .. move.parent })
			if cx then redraw(cx) end
		else
			tern.log.warn("Overseer: couldn't keep " .. move.child .. " under its parent: " .. tostring(err))
		end
		save(project, entry, queue, redraw)
	end)
end

-- After a listing: remembers where the parents are, and moves links along.
function M.follow(project, entry, redraw)
	if entry.relinking or not entry.parents or not entry.listed then return end
	local all = tern.kv.get(KEY) or {}
	local before = all[project.id] or {}
	local homes, moves = M.check(entry.parents, entry.listed, before)
	local changed = false
	for branch, path in homes do changed = changed or before[branch] ~= path end
	for branch in before do changed = changed or homes[branch] == nil end
	if changed then
		all[project.id] = if next(homes) then homes else nil
		tern.kv.set(KEY, all)
	end
	local queue = {}
	for child, parent in moves do table.insert(queue, { child = child, parent = parent, from = entry.parents[child] }) end
	if #queue == 0 then return end
	entry.relinking = true
	save(project, entry, queue, redraw)
end

return M
