-- How long ago an agent finished: the labels, the times read from omp's
-- session files, and which records are kept.
local stub = require("./stub")
local Ended = require("./ended")

local function equal(got, want, what)
	if got ~= want then error(string.format("%s: got %s, want %s", what, tostring(got), tostring(want))) end
end

for seconds, want in {
	[0] = "now", [59] = "now", [60] = "1m", [3599] = "59m", [3600] = "1h", [86399] = "23h", [86400] = "1d", [5 * 86400 + 7200] = "5d",
} do
	equal(Ended.label(seconds), want, seconds .. " s")
end

equal(Ended.epoch("1970-01-02T00:00:01Z"), 86401, "whole seconds")
equal(Ended.epoch("2024-02-29T12:00:00.181Z"), 1709208000, "a leap day, with milliseconds")
equal(Ended.epoch(""), nil, "no time")

-- One read per pane; a turn that ended meanwhile wins over the file's older time.
local runs, answer, drawn = {}, nil, 0
local function spawn(argv, _options, fn)
	table.insert(runs, argv)
	answer = fn
end
local function draw()
	drawn += 1
end
local open = { [7] = true, [8] = true, [4573970319802372] = true }
local cx = { session = { pane = function(_, pane) return open[pane] end } }
local files = { [7] = "/s/a.jsonl", [8] = "/s/b.jsonl", [4573970319802372] = "/s/c.jsonl" }
Ended.backfill(files, spawn, draw)
equal(#runs, 1, "one process for all")
equal(#runs[1], 10, "each pane with its file")
Ended.finished(cx, 8)
local justNow = Ended.at(Ended.records(), 8)
answer({ stdout = "7 2024-02-29T12:00:00.181Z\n8 2024-02-29T12:00:00Z\n4573970319802372 \n" }, cx)
equal(Ended.at(Ended.records(), 7), 1709208000, "read from the file")
equal(Ended.at(Ended.records(), 8), justNow, "the newer end stays")
equal(Ended.at(Ended.records(), 4573970319802372), nil, "an agent that never answered")
equal(drawn, 1, "drawn once")
Ended.backfill(files, spawn, draw)
equal(#runs, 1, "not read again")

-- Pane 7's record is older than 30 days: kept while the pane is open.
Ended.finished(cx, 8)
equal(Ended.at(Ended.records(), 7), 1709208000, "an open pane keeps its record")
open[7] = nil
Ended.finished(cx, 8)
equal(Ended.at(Ended.records(), 7), nil, "a closed pane's old record goes")
assert(stub.writes > 0)
