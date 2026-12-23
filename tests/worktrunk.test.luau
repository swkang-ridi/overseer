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

print("worktrunk: ok")
