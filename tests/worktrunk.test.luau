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

-- What runs in a worktree on another machine, without its session's own.
local programs = Worktrunk.parse_programs(table.concat({
	"    812 zsh             /usr/bin/zsh -l",
	"   9001 claude          claude --dangerously-skip-permissions",
	"    813 -zsh            -zsh",
	"    814 /bin/zsh        /bin/zsh -l",
	"  31337 python          python train.py --day 3",
	"  31338 pt_data_worker  python train.py --day 3",
	"",
}, "\n"))
assert(#programs == 2, "the shell and the agent aren't listed")
assert(programs[1].pid == "31337" and programs[1].command == "python train.py --day 3", programs[1].command)
assert(#Worktrunk.parse_programs("") == 0)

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
