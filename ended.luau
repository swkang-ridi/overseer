-- When each agent last finished a turn, for the panel's "5m", "2h", "5d".
-- Kept in kv `agents-ended`: {[pane id] = os.time() seconds}.
local M = {}

-- A pane's record outlives its window's restarts, so it's dropped by age, and
-- only once the pane is gone.
local KEEP_S = 30 * 86400

local function key(pane)
	return string.format("%d", pane)
end

function M.records()
	local value = tern.kv.get("agents-ended")
	return if type(value) == "table" then value else {}
end

function M.at(records, pane)
	return records[key(pane)]
end

function M.finished(cx, pane)
	local all, now = M.records(), os.time()
	all[key(pane)] = now
	for id, at in all do
		if now - at > KEEP_S and not cx.session:pane(tonumber(id)) then all[id] = nil end
	end
	tern.kv.set("agents-ended", all)
end

function M.label(seconds)
	if seconds < 60 then return "now" end
	if seconds < 3600 then return string.format("%dm", seconds // 60) end
	if seconds < 86400 then return string.format("%dh", seconds // 3600) end
	return string.format("%dd", seconds // 86400)
end

-- How long ago `at` (os.time() seconds) was, in words: "12m ago".
function M.ago(at)
	local minutes = math.floor((os.time() - at) / 60)
	if minutes < 1 then return "just now" end
	if minutes < 60 then return tostring(minutes) .. "m ago" end
	local hours = math.floor(minutes / 60)
	return if hours < 48 then tostring(hours) .. "h ago" else tostring(math.floor(hours / 24)) .. "d ago"
end

-- Seconds since 1970 of an ISO "…Z" time, in plain arithmetic: os.time would
-- read the fields as local time.
function M.epoch(at)
	local y, m, d, hh, mm, ss = string.match(at or "", "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)[%.%d]*Z$")
	if not y then return nil end
	local year, month = tonumber(y), tonumber(m)
	if month <= 2 then year -= 1 end
	local era = year // 400
	local yoe = year - era * 400
	local doy = (153 * ((month + 9) % 12) + 2) // 5 + tonumber(d) - 1
	local days = era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
	return days * 86400 + tonumber(hh) * 3600 + tonumber(mm) * 60 + tonumber(ss)
end

-- Turns that ended before Overseer kept this, or while its window was closed:
-- omp's session file has the time of the agent's last message. The file's own
-- time says nothing, since every restart writes to it.
local LAST_MESSAGE = [[
while [ "$#" -gt 1 ]; do
	at=$(LC_ALL=C grep -a '^{"type":"message",.*"message":{"role":"assistant"' "$2" 2>/dev/null | tail -n 1 | grep -ao '"timestamp":"[^"]*"' | head -n 1 | cut -d '"' -f 4)
	printf '%s %s\n' "$1" "$at"
	shift 2
done
]]
local asked = {}

-- `files`: idle agents' session files by pane id; each is read once per load.
-- `spawn` is wt.spawn; done(cx) when a time was added.
function M.backfill(files, spawn, done)
	local known = M.records()
	local argv = { "/bin/sh", "-c", LAST_MESSAGE, "sh" }
	for pane, file in files do
		if not asked[pane] and not known[key(pane)] then
			asked[pane] = true
			table.insert(argv, key(pane))
			table.insert(argv, file)
		end
	end
	if #argv == 4 then return end
	spawn(argv, { timeout_ms = 15000 }, function(result, cx)
		if not result then return end
		local all, added = M.records(), false
		for id, text in string.gmatch(result.stdout or "", "(%d+) (%S+)\n") do
			local at = M.epoch(text)
			-- A turn that ended meanwhile is newer.
			if at and not all[id] then all[id], added = at, true end
		end
		if not added then return end
		tern.kv.set("agents-ended", all)
		if cx then done(cx) end
	end)
end

return M
