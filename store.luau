--!nonstrict
-- What Overseer keeps in Tern's kv store: its projects, and which Tern session
-- belongs to which worktree.

local function records(key)
	local value = tern.kv.get(key)
	if value == nil then return {} end
	assert(type(value) == "table", "Overseer storage is invalid: " .. key)
	return value
end

local function projects()
	return records("projects")
end

local function projectById(id)
	for _, project in projects() do
		if project.id == id then return project end
	end
	return nil
end

local function sessionsById(cx)
	local result = {}
	for _, session in cx.sessions:list() do result[tostring(session.id)] = session end
	return result
end

-- `bindings` lets a caller that checks many worktrees read the store once.
local function boundSession(path, sessions, bindings)
	local binding = (bindings or records("sessions"))[path]
	if binding then
		local session = sessions[tostring(binding.id)]
		if session and session.host == binding.host then return session end
	end
	return nil
end

return {
	records = records,
	projects = projects,
	projectById = projectById,
	sessionsById = sessionsById,
	boundSession = boundSession,
}
