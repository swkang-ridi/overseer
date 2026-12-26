-- Projects on another machine that Tern is attached to. Everywhere else a
-- remote worktree's path is "ssh://<destination>/<path there>", so the records
-- kept by path never mix up two machines, and worktrunk.luau runs that path's
-- git over ssh. Nothing of Overseer's is installed on the other machine.
--
-- A remote project carries `host = { name, address }`: the machine's name in
-- Tern, which is also its ssh destination, and the address Tern connects to.
local M = {}

-- One ssh connection per machine, kept for a while, so a command takes a round
-- trip instead of a login. BatchMode: a password prompt would have no terminal.
local OPTIONS = {
	"-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
	"-o", "ControlMaster=auto", "-o", "ControlPath=~/.ssh/overseer-%C", "-o", "ControlPersist=300",
}

-- The destination and the path there; nil and `path` itself for a local path.
function M.split(path)
	local host, dir = string.match(path, "^ssh://([^/]+)(/.*)$")
	if host then return host, dir end
	return nil, path
end

function M.join(host, dir)
	return if host then "ssh://" .. host .. dir else dir
end

-- A name ssh takes as a destination, never as an option.
function M.destination(name)
	return string.match(name, "^[%w_][%w._@-]*$") ~= nil
end

-- The argv that runs `argv` on `host`. ssh hands the remote shell one string,
-- so every argument is quoted.
function M.argv(host, argv)
	local words = {}
	for _, arg in ipairs(argv) do
		table.insert(words, "'" .. string.gsub(arg, "'", "'\\''") .. "'")
	end
	local command = { "ssh" }
	for _, option in ipairs(OPTIONS) do table.insert(command, option) end
	table.insert(command, "--")
	table.insert(command, host)
	table.insert(command, table.concat(words, " "))
	return command
end

-- "devbox" of "me@devbox".
function M.label(project)
	return string.match(project.host.name, "([^@]+)$") or project.host.name
end

-- The host a project is on, as Tern lists it now; nil when it isn't attached.
function M.find(cx, project)
	for _, host in cx.hosts:list() do
		if project.host then
			if host.address == project.host.address then return host end
		elseif host.kind == "local" then
			return host
		end
	end
	return nil
end

function M.connected(cx, project)
	if not project.host then return true end
	local host = M.find(cx, project)
	return host ~= nil and host.state == "connected"
end

-- Which remote hosts are connected, to notice when that changes.
function M.signature(cx)
	local names = {}
	for _, host in cx.hosts:list() do
		if host.kind == "remote" and host.state == "connected" then table.insert(names, host.address or host.name) end
	end
	return table.concat(names, "\n")
end

-- Shows the project's host, so a session created next is there, then calls
-- fn(cx). Right away when Tern is attached to it; otherwise it connects first.
-- fn(cx, err) when that fails.
function M.enter(cx, project, fn)
	local host = M.find(cx, project)
	if host and host.state == "connected" then
		if not host.current then cx.hosts:switch(host.id) end
		fn(cx)
		return
	end
	-- Tern is already at it, and says so itself.
	if host and host.state ~= "failed" then
		fn(cx, M.label(project) .. " is " .. host.state .. ".")
		return
	end
	cx:toast("info", "Connecting", M.label(project))
	cx.hosts:add(project.host.address):next(function(found, err, nextCx)
		if not nextCx then return end
		if not found then fn(nextCx, tostring(err)); return end
		if not found.current then nextCx.hosts:switch(found.id) end
		fn(nextCx)
	end)
end

-- When a remote project is listed again unasked: every login counts there, and
-- one that fails may ask an ssh agent for approval each time.
local EVERY_MS, EVERY_MAX_MS = 30000, 120000
local RETRY_MS, RETRY_MAX_MS = 60000, 600000

function M.listed(entry, ok)
	entry.failures = if ok then nil else (entry.failures or 0) + 1
	entry.nextAt = tern.now() + (if ok then math.clamp((entry.listMs or 0) * 20, EVERY_MS, EVERY_MAX_MS)
		else math.min(RETRY_MS * 2 ^ (entry.failures - 1), RETRY_MAX_MS))
end

function M.due(entry)
	return tern.now() >= (entry.nextAt or 0)
end

return M
