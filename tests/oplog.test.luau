-- What a finished operation's output says went wrong (oplog.warnings).
local Oplog = require("./oplog")

local function check(name, lines, count, detail)
	local found, got = Oplog.warnings(lines)
	if #found ~= count or got ~= detail then
		error(string.format("%s: got %d %q, want %d %q", name, #found, tostring(got), count, tostring(detail)))
	end
end

check("a wrapped error is kept whole", {
	"◎ Running pre-remove hook",
	"ERROR: This repository requires",
	"SSH certificate authentication.",
	"",
	"Worktree removal command completed; review output above",
}, 1, "ERROR: This repository requires SSH certificate authentication.")

check("an error comes before an earlier warning", {
	"▲ Using a cached lockfile",
	"✗ pre-start hook failed",
	"  exit status 1",
}, 2, "✗ pre-start hook failed exit status 1")

check("the next mark ends a message", { "▲ Discarding changes", "✓ Removed topic" }, 1, "▲ Discarding changes")

check("a hook's echoed command and an approval prompt aren't trouble", {
	"◎ Running post-create",
	"  echo 'error: not real'",
	"▲ repo needs approval to run 1 command:",
}, 0, nil)

local long = { "error: " .. string.rep("가", 600) }
local _, cut = Oplog.warnings(long)
assert(utf8.len(cut) == 400 and string.sub(cut, -3) == "…", "a long message is cut at a character")

print("oplog: ok")
