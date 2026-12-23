-- Which GitHub repository a remote URL names (worktrunk.github_repo).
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

print("worktrunk: ok")
