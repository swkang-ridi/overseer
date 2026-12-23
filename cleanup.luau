--!nonstrict
-- Clean up merged worktrees…, on a project's menu: finds the worktrees whose
-- work is done, wherever they were made, lets you pick, and deletes those.
--
-- Offered: a branch with a merged pull request that has all of its commits and
-- none still open, no uncommitted or untracked files, no open session, no
-- program running in the directory, and not locked. Nothing is picked for you.
-- The deletion itself checks again (see beginRemoval).
local wt = require("./worktrunk")
local Store = require("./store")

-- The window's functions and its one confirmation card.
local window
local function init(functions) window = functions end

-- Checks and `du` run this many at once, deletions fewer: each one reads or
-- deletes a whole checkout.
local CHECKS, DELETIONS = 4, 2

-- Runs step(item, next) for every item, CHECKS at a time, then done(cx).
-- `next(cx)` ends a step.
local function each(items, step, done, cx)
	local index, active = 0, 0
	local function start()
		index += 1
		local item = items[index]
		if not item then return end
		active += 1
		step(item, function(nextCx)
			active -= 1
			start()
			if active == 0 then done(nextCx) end
		end)
	end
	if #items == 0 then done(cx); return end
	for _ = 1, CHECKS do start() end
end

-- "~/work/app" for a path under your home directory.
local function short(path)
	local home = tern.getenv("HOME")
	if home and string.sub(path, 1, #home + 1) == home .. "/" then return "~" .. string.sub(path, #home + 1) end
	return path
end

-- Every directory in `paths`, and all their parents, as a set.
local function occupied(paths)
	local set = {}
	for _, path in paths do
		while path ~= "" and not set[path] do
			set[path] = true
			path = string.match(path, "^(.*)/[^/]*$") or ""
		end
	end
	return set
end

local function measure(request, cx)
	each(request.items, function(item, next)
		wt.disk_usage(item.path, function(kb, nextCx)
			item.kb = kb
			if nextCx and window.confirming() == request then window.redraw(nextCx) end
			next(nextCx)
		end)
	end, function() end, cx)
end

local function open(cx, id)
	local project = Store.projectById(id)
	if not project then window.report(cx, "Project not found. Refresh Projects."); return end
	local request = { id = window.token(), kind = "cleanup", path = project.path, label = project.name, project = id, scanning = true }
	window.confirm(request)
	window.redraw(cx)

	-- Whether the search goes on: an error ends it, and so does Cancel.
	local function failed(result, err, nextCx)
		if not nextCx or window.confirming() ~= request then return true end
		if result then return false end
		window.confirm(nil)
		window.report(nextCx, err, "Couldn't look for merged worktrees")
		window.redraw(nextCx)
		return true
	end

	wt.list(project, function(trees, err, listCx)
		if failed(trees, err, listCx) then return end
		local sessions = Store.sessionsById(listCx)
		local candidates, branches = {}, {}
		for _, tree in trees do
			if tree.branch and not tree.is_main and not tree.prunable and not tree.locked
				and not window.busy(tree.path) and not Store.boundSession(tree.path, sessions) then
				table.insert(candidates, tree)
				table.insert(branches, tree.branch)
			end
		end
		wt.merged_pull_requests(project, branches, function(merged, mergedErr, mergedCx)
			if failed(merged, mergedErr, mergedCx) then return end
			wt.working_directories(function(paths, pathsErr, pathsCx)
				if failed(paths, pathsErr, pathsCx) then return end
				local inUse, found, items = occupied(paths), {}, {}
				for _, tree in candidates do
					if merged[tree.branch] and not inUse[tree.path] then table.insert(found, tree) end
				end
				each(found, function(tree, next)
					local pr = merged[tree.branch]
					wt.finished(tree, pr.heads, function(finished, env, nextCx)
						if finished then
							table.insert(items, {
								path = tree.path, label = tree.branch, pr = pr.number, env = env,
								folder = short(string.match(tree.path, "^(.*)/[^/]*$") or ""),
								worktree = { path = tree.path, branch = tree.branch, is_main = false },
							})
						end
						next(nextCx)
					end)
				end, function(doneCx)
					if failed(true, nil, doneCx) then return end
					if #items == 0 then
						window.confirm(nil)
						doneCx:toast("info", "Nothing to clean up", "No finished worktree has a merged pull request.")
						window.redraw(doneCx)
						return
					end
					table.sort(items, function(a, b)
						if a.folder ~= b.folder then return a.folder < b.folder end
						return if a.label == b.label then a.path < b.path else a.label < b.label
					end)
					request.items, request.scanning = items, nil
					window.redraw(doneCx)
					measure(request, doneCx)
				end, pathsCx)
			end)
		end)
	end)
end

-- A click on a worktree in the card, or on a folder: all of its worktrees.
local function pick(cx, index)
	local request = window.confirming()
	local item = request and request.kind == "cleanup" and request.items and request.items[tonumber(index)]
	if not item then return end
	item.picked = not item.picked
	window.redraw(cx)
end

local function pickFolder(cx, folder)
	local request = window.confirming()
	if not request or request.kind ~= "cleanup" or not request.items then return end
	local all = true
	for _, item in request.items do
		if item.folder == folder and not item.picked then all = false end
	end
	for _, item in request.items do
		if item.folder == folder then item.picked = not all end
	end
	window.redraw(cx)
end

-- The deletions under way: { project, items, next }. In memory: a reload ends
-- the ones not started.
local run

local function start(cx, request)
	if run then window.report(cx, "Worktrees are still being deleted.", "Clean up is running"); return end
	local picked = {}
	for _, item in request.items or {} do
		if item.picked then table.insert(picked, item) end
	end
	if #picked == 0 then return end
	window.confirm(nil)
	run = { project = request.project, items = picked, next = 1 }
	cx:toast("info", "Deleting " .. #picked .. (if #picked == 1 then " worktree" else " worktrees"))
	window.redraw(cx)
end

-- Starts the next deletions, and says how it went after the last; from the tick.
local function pump(cx)
	if not run or not cx then return end
	local busy = 0
	for index = 1, run.next - 1 do
		if window.busy(run.items[index].path) then busy += 1 end
	end
	local item = run.items[run.next]
	if item and busy < DELETIONS then
		run.next += 1
		window.beginRemoval(cx, {
			id = window.token(), kind = "delete", path = item.path, label = item.label, project = run.project,
			worktree = item.worktree, force = false, keepIfDirty = true, quiet = true,
		})
		return
	end
	if item or busy > 0 then return end
	local deleted = 0
	for _, done in run.items do
		if not tern.fs.exists(done.path) then deleted += 1 end
	end
	local kept = #run.items - deleted
	run = nil
	cx:toast(if kept > 0 then "error" else "info", "Deleted " .. deleted .. (if deleted == 1 then " worktree" else " worktrees"),
		if kept > 0 then kept .. " kept: changed since, or couldn't be deleted." else "Their disk space comes back in the background.")
end

return {
	init = init,
	open = open,
	pick = pick,
	pickFolder = pickFolder,
	start = start,
	pump = pump,
	running = function() return run ~= nil end,
}
