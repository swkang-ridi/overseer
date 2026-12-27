-- Groups of projects in the panel. A project's record names its group, and
-- that's all a group is: it exists while a project is in it, and it stands
-- where its first project does in the list of projects.
local Store = require("./store")
local Prefs = require("./prefs")

local M = {}

-- The window's functions: report, redraw.
local window
function M.init(with)
	window = with
end

-- What the panel lists, from project records or panel rows: groups, each
-- { name, projects }, and projects in none, each { projects = { it } }.
function M.items(all)
	local items, byName = {}, {}
	for _, project in all do
		local name = project.group
		if name and byName[name] then
			table.insert(byName[name].projects, project)
		else
			local item = { name = name, projects = { project } }
			if name then byName[name] = item end
			table.insert(items, item)
		end
	end
	return items
end

function M.folded()
	return Store.records("groups-folded")
end

function M.toggle(name)
	local folded = M.folded()
	folded[name] = if folded[name] then nil else true
	tern.kv.set("groups-folded", folded)
end

-- Lets `edit` change the items and keeps the result; whether anything changed.
local function change(edit)
	local before = Store.projects()
	local items = M.items(before)
	edit(items)
	local after, kept = {}, {}
	for _, item in items do
		for _, project in item.projects do
			table.insert(after, { project = project, group = item.name })
			if item.name then kept[item.name] = true end
		end
	end
	local same = #after == #before
	for index, entry in after do
		same = same and before[index] == entry.project and entry.project.group == entry.group
	end
	if same then return false end
	local all = {}
	for index, entry in after do
		entry.project.group = entry.group
		all[index] = entry.project
	end
	tern.kv.set("projects", all)
	local folded, forgotten = M.folded(), false
	for name in table.clone(folded) do
		if not kept[name] then folded[name], forgotten = nil, true end
	end
	if forgotten then tern.kv.set("groups-folded", folded) end
	return true
end

-- Where a project ({ project = id }) or a group ({ group = name }) is: its
-- item's index, and a grouped project's place in its group.
local function locate(items, what)
	for index, item in items do
		if what.group and item.name == what.group then return index, nil end
		for place, project in item.projects do
			if what.project and project.id == what.project then return index, if item.name then place else nil end
		end
	end
	return nil, nil
end

-- Takes it out, as an item of its own. A group left empty stays in `items`, so
-- it can still be a target; `change` drops it.
local function lift(items, what)
	local index, place = locate(items, what)
	if not index then return nil, nil end
	if place then return { projects = { table.remove(items[index].projects, place) } }, index end
	return table.remove(items, index), index
end

-- A drag within one container: a group's projects, or a run of projects in
-- none or of groups. `to` is the new 0-based place in it.
function M.within(what, to)
	return change(function(items)
		local index, place = locate(items, what)
		if not index then return end
		local list, first, last = items, index, index
		if place then
			list, first, last = items[index].projects, 1, #items[index].projects
			index = place
		else
			local grouped = items[index].name ~= nil
			while first > 1 and (items[first - 1].name ~= nil) == grouped do first -= 1 end
			while last < #items and (items[last + 1].name ~= nil) == grouped do last += 1 end
		end
		table.insert(list, math.clamp(first + to, first, last), table.remove(list, index))
	end)
end

-- A project or group let go on something outside its container. `at` is
-- { project = id, after = whether below it }, { group = name } for a group's
-- header, { group = name, above = true }, or nil for below everything.
function M.drop(what, at)
	return change(function(items)
		if at and not locate(items, at) or not locate(items, what) then return end
		local item, from = lift(items, what)
		if not at then table.insert(items, item); return end
		local index, place = locate(items, at)
		-- Dropped on itself.
		if not index then table.insert(items, from, item); return end
		local host, after = items[index], if at.after then 1 else 0
		if item.name and host.name then
			-- A group takes the other one's place.
			table.insert(items, if from <= index then index + 1 else index, item)
		elseif host.name and not at.above then
			table.insert(host.projects, if place then place + after else 1, item.projects[1])
		else
			table.insert(items, index + after, item)
		end
	end)
end

-- Puts a project last in the group `name`, a new one in its place if need be;
-- without a name, right below the group it's in.
function M.join(id, name)
	return change(function(items)
		local index, place = locate(items, { project = id })
		local at = name and locate(items, { group = name })
		if not index or (not name and not place) or (at and at == index) then return end
		local item = lift(items, { project = id })
		if at then
			at = locate(items, { group = name })
			table.insert(items[at].projects, item.projects[1])
		else
			item.name = name
			table.insert(items, if place then index + 1 else index, item)
		end
	end)
end

-- Returns whether it's renamed, or false and why not.
function M.rename(name, new)
	if new == name then return true end
	local items = M.items(Store.projects())
	if not locate(items, { group = name }) then return false, "Group not found." end
	if locate(items, { group = new }) then return false, "There's already a group with that name." end
	local folded = M.folded()
	if folded[name] then
		folded[new] = true
		tern.kv.set("groups-folded", folded)
	end
	change(function(all) all[locate(all, { group = name })].name = new end)
	return true
end

-- Takes a group apart; its projects stay where they are.
function M.ungroup(name)
	change(function(items)
		local index = locate(items, { group = name })
		if not index then return end
		for offset, project in table.remove(items, index).projects do
			table.insert(items, index + offset - 1, { projects = { project } })
		end
	end)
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
				M.join(id, name)
				window.redraw(namedCx)
			end)
	end
	local items = {}
	for _, group in M.items(Store.projects()) do
		if group.name then
			local names = {}
			for _, member in group.projects do table.insert(names, member.name) end
			table.insert(items, {
				label = group.name, detail = table.concat(names, ", "), icon = "folder", current = project.group == group.name, name = group.name,
			})
		end
	end
	if #items == 0 then create(cx); return end
	table.insert(items, { label = "New group…", icon = "folder-plus", create = true })
	if project.group then table.insert(items, { label = "No group", icon = "folder-minus" }) end
	cx:pick({
		items = items, icon = "folder", action = "move", placeholder = "Move " .. project.name .. " to a group…",
	}):next(function(item, _err, nextCx)
		if not item or not nextCx then return end
		if item.create then create(nextCx); return end
		M.join(id, item.name)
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
