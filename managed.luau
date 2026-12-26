-- Which worktrees the Projects panel lists: the ones Overseer created, the
-- sub-worktrees agents made under them, and the ones you added. The primary
-- checkout and other worktrees stay out, and no `git status` runs for them.
--
-- kv `created-worktrees`: {[projectId]: {paths, pending, hidden?, imported}}
--   paths     {[path]: true}, the listed worktrees
--   pending   {[branch]: created}, finished creations whose path isn't known
--             yet. A failed one (false) waits for one listing only: its setup
--             may have failed before or after the worktree was made.
--   hidden    {[path]: true}, worktrees you removed from the panel. Needed
--             because a sub-worktree's link would bring it back.
--   imported  true once creations from before this record were read from ops.log
local oplog = require("./oplog")

local M = {}
local KEY = "created-worktrees"

local function projectRecord(all, id)
	if not all[id] then all[id] = { paths = {}, pending = {} } end
	return all[id]
end

-- Notes finished creations ({job, status} each). A job knows only its branch;
-- the next listing that has the branch gives the path.
function M.finish(finished)
	local all
	for _, result in finished do
		local job = result.job
		if job.kind == "create" then
			all = all or tern.kv.get(KEY) or {}
			projectRecord(all, job.project).pending[job.branch] = result.status == 0
		end
	end
	if all then tern.kv.set(KEY, all) end
end

-- Lists the worktree at `path` from now on, or leaves it out.
function M.show(projectId, path, shown)
	local all = tern.kv.get(KEY) or {}
	local record = projectRecord(all, projectId)
	record.hidden = record.hidden or {}
	record.paths[path] = if shown then true else nil
	record.hidden[path] = if shown then nil else true
	tern.kv.set(KEY, all)
end

-- The worktrees you removed from the panel, {[path]: true}.
function M.hidden(projectId)
	local record = (tern.kv.get(KEY) or {})[projectId]
	return record and record.hidden or {}
end

-- Branches whose newest finished operation in ops.log is a creation. The log
-- names projects, not repositories, so two projects of one name can't be told apart.
local function createdBefore(project, projects)
	local created, seen = {}, {}
	-- Overseer creates none on another machine.
	if project.host then return created end
	for _, other in projects do
		if other.id ~= project.id and not other.host and other.name == project.name then return created end
	end
	for _, event in oplog.recent(200) do
		local branch = event.branch
		if event.project == project.name and type(branch) == "string" and not seen[branch]
			and event.event == "finished" and (event.op == "create" or event.op == "remove") then
			seen[branch] = true
			if event.op == "create" then created[branch] = true end
		end
	end
	return created
end

-- The worktrees of `trees` (a complete Git listing) to show, in its order.
-- `parents` holds the sub-worktree links, branch -> parent branch. `recent`
-- ({[path]: true}, see orca.luau) are shown for now, unless you took them out.
function M.select(project, projects, trees, parents, recent)
	local all = tern.kv.get(KEY) or {}
	local record = projectRecord(all, project.id)
	local paths, pending, hidden = record.paths, record.pending, record.hidden or {}
	local changed = not record.imported
	local before = if record.imported then {} else createdBefore(project, projects)
	record.imported = true

	local created, byBranch, stillHidden = {}, {}, {}
	for _, tree in trees do
		if tree.is_main then continue end
		local branch = tree.branch
		if branch then byBranch[branch] = tree end
		if branch and pending[branch] ~= nil then
			created[tree.path] = true
		elseif hidden[tree.path] then
			stillHidden[tree.path] = true
		elseif paths[tree.path] or (branch and before[branch]) then
			created[tree.path] = true
		end
	end
	for path in hidden do
		if not stillHidden[path] then changed = true end
	end
	local function underCreated(branch)
		local seen = {}
		branch = parents[branch]
		while branch and byBranch[branch] and not seen[branch] do
			if created[byBranch[branch].path] then return true end
			seen[branch] = true
			branch = parents[branch]
		end
		return false
	end

	local visible, kept = {}, {}
	for _, tree in trees do
		if created[tree.path] or (not tree.is_main and not stillHidden[tree.path] and tree.branch and underCreated(tree.branch)) then
			table.insert(visible, tree)
			kept[tree.path] = true
			changed = changed or not paths[tree.path]
		elseif recent and recent[tree.path] and not tree.is_main and not stillHidden[tree.path] then
			table.insert(visible, tree)
		end
	end
	for path in paths do
		if not kept[path] then changed = true end
	end
	-- A listing begun before a creation finished may lack its worktree, so a
	-- successful one keeps waiting.
	for branch, succeeded in pending do
		if byBranch[branch] or not succeeded then
			pending[branch] = nil
			changed = true
		end
	end
	if changed then
		record.paths, record.hidden = kept, stillHidden
		tern.kv.set(KEY, all)
	end
	return visible
end

return M
