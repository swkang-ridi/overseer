--!nonstrict
-- Adding a project: the folder picker and what happens with the chosen folder.
local wt = require("./worktrunk")
local Store = require("./store")
local Remote = require("./remote")

-- The window's functions.
local navigator, notificationLabel, report
local function init(window)
	navigator, notificationLabel, report = window.navigator, window.notificationLabel, window.report
end

-- AppleScript for macOS's native folder picker; the start folder arrives as an
-- argument, so no path is ever spliced into the script text.
local CHOOSE_FOLDER = {
	"on run argv",
	'POSIX path of (choose folder with prompt "Choose a Git repository to add to Projects" default location (POSIX file (item 1 of argv)))',
	"end run",
}

-- Where the picker starts: beside the last project added, else ~/code, else ~.
local function pickerStart()
	local last = tern.kv.get("picker-start")
	if type(last) == "string" and tern.fs.exists(last) then return last end
	local home = tern.getenv("HOME") or "/"
	if tern.fs.exists(home .. "/code") then return home .. "/code" end
	return home
end

local picking = false
-- Defined below; addPicked reopens the picker after a non-repository choice,
-- in either picker (native on macOS, Tern's own elsewhere; see pickLocal).
local pickLocal

-- `host`: the machine `path` is on, when that isn't this one.
local function addPicked(cx, path, host)
	wt.inspect(path, function(project, err, nextCx, notRepo)
		if not nextCx then return end
		if not project then
			if notRepo and not host then
				-- Let them choose again, starting where they were.
				report(nextCx, err, "Not a Git repository")
				tern.kv.set("picker-start", path)
				pickLocal(nextCx)
			else
				report(nextCx, err, "Project not added")
			end
			return
		end
		for _, existing in Store.projects() do
			if existing.id == project.id then
				nextCx:toast("info", "Already in Projects", notificationLabel(existing.name))
				return
			end
		end
		if project.base == "" then
			report(nextCx, "Check out a branch, then add it again.", "No base branch found")
			return
		end
		project.host = host
		local all = Store.projects()
		table.insert(all, project)
		tern.kv.set("projects", all)
		if not host then tern.kv.set("picker-start", string.match(project.path, "^(.*)/[^/]+$") or project.path) end
		nextCx:toast("info", "Project added", notificationLabel(project.name))
		navigator(nextCx)
	end)
end

-- The Git repositories of another machine, to add one.
local function pickRemote(cx, host)
	cx:toast("info", "Looking for repositories", host.name)
	wt.repositories(host.name, function(home, paths, err, nextCx)
		if not nextCx then return end
		if not home then report(nextCx, err, "Couldn't reach " .. host.name); return end
		local function short(path)
			return if string.sub(path, 1, #home + 1) == home .. "/" then "~" .. string.sub(path, #home + 1) else path
		end
		local items = {}
		for _, path in paths do
			table.insert(items, { label = string.match(path, "([^/]+)$"), detail = short(path), icon = "folder", path = path })
		end
		table.insert(items, { label = "Type a path…", detail = "A repository that isn't listed", icon = "keyboard" })
		nextCx:pick({
			items = items, icon = "folder-open", action = "add", placeholder = "Add a repository on " .. host.name,
		}):next(function(item, _pickErr, pickedCx)
			if not item or not pickedCx then return end
			if item.path then addPicked(pickedCx, Remote.join(host.name, item.path), host); return end
			pickedCx:prompt({ value = "~/", placeholder = "Repository folder on " .. host.name, icon = "folder-open", action = "add" })
				:next(function(text, _promptErr, typedCx)
					if not text or not typedCx then return end
					local typed = string.gsub(string.gsub(text, "^%s+", ""), "%s+$", "")
					if string.sub(typed, 1, 1) == "~" then typed = home .. string.sub(typed, 2) end
					if string.sub(typed, 1, 1) ~= "/" then typed = home .. "/" .. typed end
					addPicked(typedCx, Remote.join(host.name, typed), host)
				end)
		end)
	end)
end

-- Opens the folder picker; choosing a Git repository adds it right away.
-- macOS has a native one (osascript); every other host gets Tern's own.
function pickLocal(cx)
	if picking then
		cx:toast("info", "Folder picker already open", "Choose a folder or cancel it.")
		return
	end
	picking = true
	if not tern.fs.exists("/usr/bin/osascript") then
		local function join(dir, name)
			if dir:sub(-1) == "/" then return dir .. name end
			return dir .. "/" .. name
		end
		-- At most 400 of the folder names, sorted, as paths in `path`.
		local function first(names, path)
			table.sort(names, function(a, b) return a:lower() < b:lower() end)
			local kept = {}
			for _, name in names do
				table.insert(kept, join(path, name))
				if #kept >= 400 then break end
			end
			return kept
		end
		-- The folders directly in `path`, hidden ones left out as macOS's
		-- dialog does (Type a path… still reaches them). find lists them in a
		-- process and tells folders from files itself, so a directory with
		-- thousands of entries costs the window's 50 ms budget only the parse.
		local function list(path, done)
			wt.folders(path, function(result, nextCx, startErr)
				if not nextCx then return end
				local names = {}
				if not result then
					-- No find on this host (unusual): read the one folder here.
					local ok, entries = pcall(tern.fs.list, path)
					if not ok then done(nextCx, nil, startErr .. " / " .. tostring(entries)); return end
					for _, name in entries do
						-- A trailing slash makes exists() follow links and reject files.
						if name:sub(1, 1) ~= "." and tern.fs.exists(join(path, name) .. "/") then table.insert(names, name) end
						if #names >= 2000 then break end
					end
				elseif result.status ~= 0 and (result.stdout or "") == "" then
					done(nextCx, nil, (result.stderr or ""):match("^%s*(.-)%s*$"))
					return
				else
					for line in (result.stdout or ""):gmatch("[^\n]+") do
						table.insert(names, line:match("([^/]+)$") or line)
						if #names >= 2000 then break end
					end
				end
				done(nextCx, first(names, path), nil)
			end)
		end
		-- One folder per pick, every row carrying its path, so the chain keeps
		-- no state. A non-repository choice reopens it where the person was.
		local at
		at = function(path)
			-- Absolute, without `.`, `..` or doubled and trailing slashes.
			local parts = {}
			for part in path:gmatch("[^/]+") do
				if part == ".." then table.remove(parts) elseif part ~= "." then table.insert(parts, part) end
			end
			path = "/" .. table.concat(parts, "/")
			list(path, function(nextCx, here, err)
				if not here then
					picking = false
					report(nextCx, "Couldn't read " .. path .. ": " .. tostring(err), "Folder picker failed")
					return
				end
				local items = {
					{ label = "Use this folder", detail = path, icon = "check", act = "choose", path = path },
					{ label = "Type a path…", detail = "Jump straight to a folder", icon = "keyboard", act = "type", path = path },
				}
				local parent = path:match("^(.*)/[^/]+$")
				if parent then
					if parent == "" then parent = "/" end
					table.insert(items, { label = "..", detail = parent, icon = "arrow-up", act = "into", path = parent })
				end
				for _, folder in here do
					table.insert(items, { label = folder:match("([^/]+)$"), detail = folder, icon = "folder", act = "into", path = folder })
				end
				nextCx:pick({
					placeholder = "Folder in " .. path,
					icon = "folder-open",
					action = "open folder",
					items = items,
				}):next(function(item, _pickErr, afterCx)
					if not afterCx or not item then picking = false; return end
					if item.act == "choose" then
						picking = false
						addPicked(afterCx, item.path)
					elseif item.act == "type" then
						afterCx:prompt({ value = item.path, placeholder = "Folder path", icon = "folder-open", action = "go" })
							:next(function(text, _promptErr, typedCx)
								if not typedCx then picking = false; return end
								if text == nil then at(item.path); return end
								local typed = text:gsub("^%s+", ""):gsub("%s+$", "")
								local home = tern.getenv("HOME")
								if home and typed:sub(1, 1) == "~" then typed = home .. typed:sub(2) end
								-- A relative path starts from the folder shown.
								if typed ~= "" and typed:sub(1, 1) ~= "/" then typed = join(item.path, typed) end
								local isFile = typed ~= "" and tern.fs.exists(typed) and not tern.fs.exists(typed .. "/")
								if typed == "" or (not isFile and not tern.fs.exists(typed)) then
									if typed ~= "" then report(typedCx, "No such folder: " .. typed, "Folder picker") end
									at(item.path)
									return
								end
								if isFile then
									report(typedCx, "Not a folder: " .. typed, "Folder picker")
									at(item.path)
									return
								end
								at(typed)
							end)
					else
						at(item.path)
					end
				end)
			end)
		end
		at(pickerStart())
		return
	end
	local argv = { "/usr/bin/osascript" }
	for _, line in CHOOSE_FOLDER do
		table.insert(argv, "-e")
		table.insert(argv, line)
	end
	table.insert(argv, pickerStart())
	-- The picker waits for the user; give up after 30 minutes untouched.
	wt.spawn(argv, { timeout_ms = 30 * 60 * 1000 }, function(result, nextCx, startErr)
		picking = false
		if not nextCx then return end
		if not result then report(nextCx, "Couldn't open the folder picker: " .. startErr, "Folder picker failed"); return end
		if result.status ~= 0 then
			-- Cancel (AppleScript error -128), timeouts, and pickers ended by a
			-- signal (status -1, e.g. a plugin reload) need no message.
			if result.status == -1 or string.find(result.stderr or "", "-128", 1, true) then return end
			report(nextCx, "Couldn't open the folder picker: " .. ((result.stderr or ""):match("^%s*(.-)%s*$")), "Folder picker failed")
			return
		end
		local path = (result.stdout or ""):match("^%s*(.-)%s*$")
		if #path > 1 then path = path:gsub("/+$", "") end
		addPicked(nextCx, path)
	end)
end

-- Add project: on this machine, or on one Tern is connected to.
local function pickProject(cx)
	local items = { { label = "This Mac", icon = "folder" } }
	for _, host in cx.hosts:list() do
		if host.kind == "remote" and host.state == "connected" and Remote.destination(host.name) then
			table.insert(items, { label = host.name, detail = "Over SSH", icon = "server", host = { name = host.name, address = host.address } })
		end
	end
	if #items == 1 then pickLocal(cx); return end
	cx:pick({
		items = items, icon = "folder-plus", action = "choose", placeholder = "Where is the repository?",
	}):next(function(item, _err, nextCx)
		if not item or not nextCx then return end
		if item.host then pickRemote(nextCx, item.host) else pickLocal(nextCx) end
	end)
end

return {
	init = init,
	pickProject = pickProject,
}
