-- Paths on another machine, the ssh commands made for them, and how often a
-- remote project is listed.
local stub = require("./stub")
local Remote = require("./remote")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what, tostring(got), tostring(want))) end
end

local host, dir = Remote.split("ssh://me@devbox/home/me/work/api")
equal(host, "me@devbox", "host")
equal(dir, "/home/me/work/api", "dir")
equal(Remote.join(host, dir), "ssh://me@devbox/home/me/work/api", "join")
host, dir = Remote.split("/Users/me/api")
equal(host, nil, "a local path has no host")
equal(dir, "/Users/me/api", "a local path stays as it is")
equal(Remote.join(nil, "/Users/me/api"), "/Users/me/api", "joining without a host")

-- The remote shell gets one word per argument, whatever is in it.
local argv = Remote.argv("me@devbox", { "git", "-C", "/home/me/it's $HOME; rm -rf x", "log" })
equal(argv[1], "ssh", "program")
equal(argv[#argv], [['git' '-C' '/home/me/it'\''s $HOME; rm -rf x' 'log']], "command")
equal(argv[#argv - 1], "me@devbox", "destination")
equal(argv[#argv - 2], "--", "nothing after the destination is an option")

for name, want in {
	["me@devbox"] = true, ["devbox.example.com"] = true, ["box-1"] = true,
	["-oProxyCommand=x"] = false, ["dev box"] = false, ["a/b"] = false, [""] = false,
} do
	equal(Remote.destination(name), want, "destination " .. name)
end

-- Due 30 s after a quick listing, later after a slow one; failures back off.
local entry = {}
local function wait()
	return entry.nextAt - stub.now
end
stub.now = 1000
assert(Remote.due(entry), "a new project is due")
entry.listMs = 200
Remote.listed(entry, true)
equal(wait(), 30000, "quick listing")
assert(not Remote.due(entry), "not due right after a listing")
entry.listMs = 4000
Remote.listed(entry, true)
equal(wait(), 80000, "slow listing")
for _, want in { 60000, 120000, 240000, 480000, 600000, 600000 } do
	Remote.listed(entry, false)
	equal(wait(), want, "after a failure")
end
Remote.listed(entry, true)
Remote.listed(entry, false)
equal(wait(), 60000, "a success starts the count over")
