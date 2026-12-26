-- An Orca agent's conversation as Markdown (conversation.luau).
local Conversation = require("./conversation")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s:\n--- got\n%s\n--- want\n%s", what, got, want)) end
end
local function said(role, text, ...)
	local tools = {}
	for _, name in { ... } do table.insert(tools, { name = name }) end
	return { kind = "message", role = role, text = text, tools = if #tools > 0 then tools else nil }
end

equal(Conversation.markdown({ agent = "claude", limited = true, state = "done", entries = {
	said("user", "Compare the runs"), said("assistant", "", "Bash"), said("assistant", "", "Bash"), said("assistant", "", "Read"),
	said("assistant", " Halfway. "), said("user", "Go on"), said("assistant", "", "Bash"), said("assistant", "**B** wins."), said("assistant", "", "Monitor"),
} }, "runs"), table.concat({
	"`runs`", "*Only the newest messages. Open it in Orca for the rest.*",
	"---\n\n**You**", "Compare the runs",
	"---\n\n**Claude**", "*Used Bash, Read*", "Halfway.",
	"---\n\n**You**", "Go on",
	"---\n\n**Claude**", "*Used Bash*", "## Latest reply", "**B** wins.", "*Used Monitor*",
}, "\n\n"), "a conversation")

equal(Conversation.markdown({ entries = { said("user", "Start") }, state = "working" }, "w"),
	"`w`\n\n---\n\n**You**\n\nStart\n\n*Working…*", "no reply yet")
equal(Conversation.markdown({}, "w"), "`w`\n\nNothing said yet.", "empty")

-- A long message is cut between characters.
local long = Conversation.markdown({ entries = { said("assistant", "a" .. string.rep("가", 9000)) } }, "w")
assert(#long < 20300, "cut")
assert(utf8.len(long), "still UTF-8")
