-- Which GitHub repository a remote URL names (worktrunk.github_repo), and the
-- sub-worktree links in Git config (worktrunk.parse_links).
local Worktrunk = require("./worktrunk")

for url, want in {
	["git@github.com:owner/repo.git"] = "owner/repo",
	["https://github.com/owner/repo"] = "owner/repo",
	["ssh://git@github.com/owner/repo.git"] = "owner/repo",
	-- An SSH host alias for a second account.
	["git@github.com-work:owner/repo.git"] = "owner/repo",
	["ssh://git@github.com_work/owner/my.repo.git"] = "owner/my.repo",
	-- Other hosts aren't GitHub, whatever their names start with.
	["git@github.company.com:owner/repo.git"] = "none",
	["git@gitlab.com:owner/repo.git"] = "none",
	["/srv/git/repo.git"] = "none",
} do
	local owner, name = Worktrunk.github_repo(url)
	local got = if owner then owner .. "/" .. name else "none"
	if got ~= want then error(string.format("%s: got %s, want %s", url, got, want)) end
end

local links = Worktrunk.parse_links(table.concat({
	"worktrunk.state.fix/a.b.vars.overseer-parent\nfeature/task\0",
	"worktrunk.state.feature/task.vars.overseer-lead\n42\0",
	"worktrunk.state.self.vars.overseer-parent\nself\0",
	"worktrunk.state.odd.vars.overseer-lead\nnot a pane\0",
	"worktrunk.state.cleared.vars.overseer-parent\n\0",
}))
local function same(got, want)
	for key, value in got do assert(want[key] == value, key .. " = " .. value) end
	for key in want do assert(got[key] ~= nil, "missing " .. key) end
end
same(links.parents, { ["fix/a.b"] = "feature/task" })
same(links.leads, { ["feature/task"] = "42" })
same(Worktrunk.parse_links("").parents, {})

-- What runs for a worktree on another machine. Block 7 is /w/task's session: its
-- agent started a training with nohup in /data, watches its log, and has an MCP
-- server; block 8's agent is idle; the last one runs in a worktree by itself.
local TASK, IDLE = "/w/task", "/w/task-2"
local found = Worktrunk.parse_programs(table.concat({
	"10\t1\t02:00\ttern\t7\t/w/task\ttern acp claude",
	"11\t10\t02:00\tnode-MainThread\t7\t/w/task\tnode claude-agent-acp",
	"12\t11\t02:00\tclaude\t7\t/w/task\tclaude --output-format stream-json",
	"13\t12\t02:00\tuv\t7\t/w/task\tuv run mcp-server",
	"14\t13\t02:00\tpython3.12\t7\t/w/task\tpython mcp-server",
	"15\t12\t00:40\tzsh\t7\t/w/task\tzsh -c tail",
	"16\t15\t00:40\ttail\t7\t/w/task\ttail -F /data/run.log",
	"20\t1\t1-02:03:04\tpython\t7\t/data\tpython driver.py",
	"21\t20\t10:00\tpython\t7\t/data\tpython train.py --day 3",
	"22\t21\t10:00\tpt_data_worker\t7\t/data\tpython train.py --day 3",
	"30\t1\t05:00\t-zsh\t8\t/w/task-2\t-zsh",
	"31\t30\t05:00\tomp\t8\t/w/task-2\tomp",
	"40\t1\t05:00\t/usr/bin/make\t\t/w/task-2/sub\tmake all",
	"41\t1\t05:00\tpython\t9\t/data\tpython other.py",
	"",
}, "\n"), { TASK, IDLE })
assert(#found[TASK] == 1, "one training, not its workers, the log or the MCP server")
assert(found[TASK][1].pid == "20" and found[TASK][1].command == "python driver.py", found[TASK][1].command)
assert(found[TASK][1].seconds == 93784, tostring(found[TASK][1].seconds))
assert(#found[IDLE] == 1 and found[IDLE][1].command == "make all", "only what runs in it")
-- The agent's own tools go through a shell.
found = Worktrunk.parse_programs("12\t1\t02:00\tclaude\t7\t/w/task\tclaude\n15\t12\t00:40\tzsh\t7\t/w/task\tzsh -c\n16\t15\t00:40\tpython\t7\t/w/task\tpython fit.py\n", { TASK })
assert(found[TASK][1].command == "python fit.py")
assert(next(Worktrunk.parse_programs("", { TASK })) == nil)

local visited = Worktrunk.parse_visited("1 main fix/a\n1 fix/a 1a2b3c\n3 x y\n9 gone gone\n", { "/w/a", "/w/b", "/w/c" })
assert(visited["/w/a"]["main"] and visited["/w/a"]["fix/a"] and visited["/w/a"]["1a2b3c"], "both ends of each checkout")
assert(visited["/w/b"] == nil and visited["/w/c"].y, "each under its own worktree")

-- Only a branch whose pull requests are all done, one of them merged.
local merged = Worktrunk.parse_merged({
	b1 = { nodes = {
		{ number = 9, state = "MERGED", headRefOid = "c2", baseRefName = "stage" },
		{ number = 4, state = "MERGED", headRefOid = "c1", baseRefName = "main" },
	} },
	b2 = { nodes = { { number = 8, state = "OPEN", headRefOid = "c3" }, { number = 3, state = "MERGED", headRefOid = "c1" } } },
	b3 = { nodes = { { number = 7, state = "CLOSED", headRefOid = "c4" } } },
	b4 = { nodes = {} },
}, { "done", "reopened", "abandoned", "no-pr" })
assert(merged.done.number == 9 and table.concat(merged.done.heads, " ") == "c2 c1", "a merged branch")
assert(merged.done.into.c2 == "stage" and merged.done.into.c1 == "main", "where each went")
merged.done = nil
assert(next(merged) == nil, "only merged branches")

print("worktrunk: ok")
