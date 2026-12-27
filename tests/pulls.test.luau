-- Which other open pull requests a worktree's row counts, and their list.
local Pulls = require("./pulls")

local function pr(number, branch, base, state)
	return { number = number, title = "T" .. number, state = state or "draft", url = "https://x/" .. number, branch = branch, base = base or "main" }
end
local function visited(...)
	local set = {}
	for _, branch in { ... } do set[branch] = true end
	return set
end
local function numbers(list)
	local out = {}
	for _, item in list or {} do table.insert(out, tostring(item.number)) end
	return table.concat(out, " ")
end

local entry = {
	worktrees = {
		{ path = "/main", branch = "main", is_main = true },
		{ path = "/task", branch = "now" },
		{ path = "/other", branch = "moved" },
		{ path = "/loose" },
		{ path = "/plain", branch = "plain" },
	},
	prs = {
		now = pr(1, "now"),
		moved = pr(3, "moved"),
		plain = pr(9, "plain", "main", "merged"),
	},
	mine = { pr(4, "now", "stage"), pr(2, "before"), pr(1, "now"), pr(3, "moved"), pr(5, "elsewhere"), pr(6, "loose") },
	visited = {
		["/main"] = visited("main", "elsewhere"),
		["/task"] = visited("now", "before", "moved", "no-pr"),
		["/loose"] = visited("loose", "now"),
	},
}
local others = Pulls.others(entry)
assert(numbers(others["/task"]) == "4 2", "an earlier branch's and the branch's second, not one another row shows: " .. numbers(others["/task"]))
assert(numbers(others["/loose"]) == "6", "a detached worktree's earlier branch: " .. numbers(others["/loose"]))
assert(others["/other"] == nil and others["/plain"] == nil, "none without more")
assert(others["/main"] == nil, "the primary checkout shows no pull requests")

local items = Pulls.items(entry, entry.worktrees[2])
assert(#items == 3 and items[1].current and not items[2].current, "the shown one first")
assert(items[1].label == "#1 Draft · T1" and items[1].detail == "now", items[1].label)
assert(items[2].url == "https://x/2" and items[2].group == "Into main", "each target's together")
assert(items[3].url == "https://x/4" and items[3].group == "Into stage", items[3].group)
items = Pulls.items(entry, entry.worktrees[4])
assert(#items == 1 and not items[1].current)
items = Pulls.items(entry, entry.worktrees[5])
assert(#items == 1 and items[1].label == "#9 Merged · T9", items[1].label)

-- Before the first lookups, or when one failed.
assert(next(Pulls.others({ worktrees = entry.worktrees })) == nil)
assert(numbers(Pulls.others({ worktrees = entry.worktrees, mine = entry.mine })["/task"]) == "4 1", "without the row's own lookup or history")

print("pulls: ok")
