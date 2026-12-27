-- Groups of projects in the panel. A project's record names its group, and
-- that's all a group is: it exists while a project is in it. The panel shows
-- the groups first and the projects in none below them, since Tern drops a
-- dragged node only outside the container it came from.
local Store = require("./store")
local Prefs = require("./prefs")

local M = {}

-- The window's functions: report, redraw.
local window
function M.init(with)
	window = with
end

-- The groups of `all` (project records or panel rows) in the panel's order,
-- each { name, projects }, and the projects in none.
function M.split(all)
	local groups, byName, loose = {}, {}, {}
	for _, project in all do
		local name = project.group
		if not name then
			table.insert(loose, project)
		else
			if not byName[name] then
				byName[name] = { name = name, projects = {} }
				table.insert(groups, byName[name])
			end
			table.insert(byName[name].projects, project)
		end
	end
	return groups, loose
end

function M.folded()
	return Store.records("groups-folded")
end

function M.toggle(name)
	local folded = M.folded()
	folded[name] = if folded[name] then nil else true
	tern.kv.set("groups-folded", folded)
end

local function save(groups, loose)
	local all, folded, forgotten = {}, M.folded(), false
	local kept = {}
	for _, group in groups do
		for _, project in group.projects do
			project.group = group.name
			kept[group.name] = true
			table.insert(all, project)
		end
	end
	for _, project in loose do
		project.group = nil
		table.insert(all, project)
	end
	tern.kv.set("projects", all)
	for name in table.clone(folded) do
		if not kept[name] then folded[name], forgotten = nil, true end
	end
	if forgotten then tern.kv.set("groups-folded", folded) end
end

local function named(groups, name)
	for index, group in groups do
		if group.name == name then return group, index end
	end
	return nil, nil
end

-- Puts a project in the group `name` (nil: in none), a new one if need be, at
-- the 0-based place `to` (nil: last). Whether it moved.
function M.place(id, name, to)
	local groups, loose = M.split(Store.projects())
	local lists = { loose }
	for _, group in groups do table.insert(lists, group.projects) end
	local moved, from
	for _, list in lists do
		for index, project in list do
			if project.id == id then
				moved, from = table.remove(list, index), index
				break
			end
		end
		if moved then break end
	end
	if not moved then return false end
	local target = loose
	if name then
		local group = named(groups, name)
		if not group then
			group = { name = name, projects = {} }
			table.insert(groups, group)
		end
		target = group.projects
	end
	local place = math.clamp((to or #target) + 1, 1, #target + 1)
	if moved.group == name and place == from then return false end
	table.insert(target, place, moved)
	save(groups, loose)
	return true
end

-- Puts a project right before or after another one, in that one's group.
function M.beside(id, other, after)
	local at = Store.projectById(other)
	if not at or id == other then return false end
	local to = 0
	for _, project in Store.projects() do
		if project.id == other then break end
		if project.group == at.group and project.id ~= id then to += 1 end
	end
	return M.place(id, at.group, if after then to + 1 else to)
end

-- Puts a group at a new 0-based place among the groups. Whether it moved.
function M.move(name, to)
	local groups, loose = M.split(Store.projects())
	local group, index = named(groups, name)
	local place = math.clamp(to + 1, 1, math.max(#groups, 1))
	if not group or place == index then return false end
	table.remove(groups, index)
	table.insert(groups, place, group)
	save(groups, loose)
	return true
end

-- Returns whether it's renamed, or false and why not.
function M.rename(name, new)
	local groups, loose = M.split(Store.projects())
	local group = named(groups, name)
	if not group then return false, "Group not found." end
	if new == name then return true end
	if named(groups, new) then return false, "There's already a group with that name." end
	group.name = new
	local folded = M.folded()
	if folded[name] then
		folded[new] = true
		tern.kv.set("groups-folded", folded)
	end
	save(groups, loose)
	return true
end

-- Takes a group apart; its projects go on top of the ones in none.
function M.ungroup(name)
	local groups, loose = M.split(Store.projects())
	local group, index = named(groups, name)
	if not group then return end
	table.remove(groups, index)
	save(groups, table.move(loose, 1, #loose, #group.projects + 1, group.projects))
end

-- Asks for a group's name and hands it to `done(name, cx)`; nothing for a blank one.
local function ask(cx, options, done)
	cx:prompt(options):next(function(text, _err, nextCx)
		if text == nil or not nextCx then return end
		local name, err = Prefs.displayName(text)
		if err then window.report(nextCx, err); return end
		if name then done(name, nextCx) end
	end)
end

-- Move to group… on a project's menu.
function M.choose(cx, id)
	local project = Store.projectById(id)
	if not project then window.report(cx, "Project not found. Refresh Projects."); return end
	local function create(nextCx)
		ask(nextCx, { placeholder = "Name of the new group for " .. project.name, icon = "folder-plus", action = "create" },
			function(name, namedCx)
				M.place(id, name)
				window.redraw(namedCx)
			end)
	end
	local groups = M.split(Store.projects())
	if #groups == 0 then create(cx); return end
	local items = {}
	for _, group in groups do
		local names = {}
		for _, member in group.projects do table.insert(names, member.name) end
		table.insert(items, {
			label = group.name, detail = table.concat(names, ", "), icon = "folder", current = project.group == group.name, name = group.name,
		})
	end
	table.insert(items, { label = "New group…", icon = "folder-plus", create = true })
	if project.group then table.insert(items, { label = "No group", icon = "folder-minus" }) end
	cx:pick({
		items = items, icon = "folder", action = "move", placeholder = "Move " .. project.name .. " to a group…",
	}):next(function(item, _err, nextCx)
		if not item or not nextCx then return end
		if item.create then create(nextCx); return end
		if item.name ~= project.group then M.place(id, item.name) end
		window.redraw(nextCx)
	end)
end

-- Rename group… on a group's menu.
function M.askName(cx, name)
	ask(cx, { value = name, placeholder = "Group name", icon = "pen", action = "rename" }, function(new, nextCx)
		local ok, err = M.rename(name, new)
		if not ok then window.report(nextCx, err, "Group not renamed"); return end
		window.redraw(nextCx)
	end)
end

return M
