"""Checks the Luau sources load, and runs the Luau tests. Needs `brew install luau`."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
SOURCES = sorted(ROOT.glob("*.luau"))

# What a module under test sees instead of Tern. kv copies tables, as Tern's does.
STUB = """
local stub = { log = {}, writes = 0 }
local values = {}
local function copy(value)
	if type(value) ~= "table" then return value end
	local result = {}
	for key, item in value do result[key] = copy(item) end
	return result
end
function stub.reset()
	values, stub.log, stub.writes = {}, {}, 0
end
stub.tern = { kv = {
	get = function(key) return copy(values[key]) end,
	set = function(key, value) values[key] = copy(value); stub.writes += 1 end,
}, now = function() return stub.now end }
return stub
"""
OPLOG = 'local stub = require("./stub")\nreturn { recent = function() return stub.log end }\n'
# Runs nothing: spawn answers with whatever the test set.
ORCA_WORKTRUNK = """
local stub = require("./stub")
stub.runs = {}
stub.lines = {}
stub.tern.json = { decode = function(value)
	value = stub.lines[value] or value
	if type(value) ~= "table" then error("not JSON") end
	return value
end }
return {
	find_executable = function(name) return if stub.orca == false then nil else "/bin/" .. name end,
	spawn = function(argv, _options, fn)
		table.insert(stub.runs, table.concat(argv, " "))
		fn({ status = 0, stdout = stub.answer }, "cx")
	end,
}
"""

FORK_WORKTRUNK = """
local stub = require("./stub")
stub.held = {}
return { spawn = function(_argv, _options, fn)
	local function answer() fn({ status = 0, stdout = stub.file }, stub.cx) end
	if stub.hold then table.insert(stub.held, answer) else answer() end
end }
"""
FORK_ORCA = """
local stub = require("./stub")
return { see = function() end, busy = function(_project, _agent, done) done(stub.busy, stub.cx) end }
"""
FORK_REMOTE = """
return {
	split = function(path) return string.match(path, "^ssh://([^/]+)(/.*)$") end,
	argv = function(_host, argv) return argv end,
	label = function() return "devbox" end,
	find = function() return { id = 1 } end,
}
"""

ADOPT_AGENTS = """
return {
	snapshot = function(cx) return cx.seen end,
	runsAgent = function(line) return string.match(line, "^%S*claude") ~= nil end,
}
"""


def run(*args, cwd=ROOT):
    # Not skipped when missing: an unchecked source can stop the plugin loading.
    if not shutil.which(args[0]):
        raise AssertionError(f"{args[0]} not found: brew install luau")
    return subprocess.run([str(arg) for arg in args], cwd=cwd, capture_output=True, text=True, timeout=60)


class LuauTests(unittest.TestCase):
    def test_sources_compile(self):
        # -O0 keeps every local in a register, so it's a little stricter than Tern
        # about Luau's limit of 200 per function, which window.luau has hit.
        for source in SOURCES:
            with self.subTest(source.name):
                result = run("luau-compile", "--null", "-O0", source)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_no_undefined_names(self):
        result = run("luau-analyze", *SOURCES)
        unknown = [line for line in (result.stdout + result.stderr).splitlines()
                   if "Unknown global" in line and "'tern'" not in line]
        self.assertEqual(unknown, [])

    def run_tests(self, module, **stubs):
        with tempfile.TemporaryDirectory(prefix="overseer-luau-") as temp:
            temp = Path(temp)
            for name, source in {"stub": STUB, **stubs}.items():
                (temp / f"{name}.luau").write_text(source)
            (temp / f"{module}.luau").write_text(
                'local tern = require("./stub").tern\n' + (ROOT / f"{module}.luau").read_text())
            shutil.copy(ROOT / "tests" / f"{module}.test.luau", temp)
            result = run("luau", f"{module}.test.luau", cwd=temp)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_managed(self):
        self.run_tests("managed", oplog=OPLOG)

    def test_oplog(self):
        self.run_tests("oplog")

    def test_blanks(self):
        self.run_tests("blanks")

    def test_worktrunk(self):
        self.run_tests("worktrunk", budget="return {}\n", remote=(ROOT / "remote.luau").read_text())

    def test_ended(self):
        self.run_tests("ended")

    def test_orca(self):
        self.run_tests("orca", worktrunk=ORCA_WORKTRUNK, remote=(ROOT / "remote.luau").read_text(),
                       ended=(ROOT / "ended.luau").read_text())

    def test_conversation(self):
        self.run_tests("conversation", orca="return {}\n", store="return {}\n", budget="return {}\n", fork="return {}\n")

    def test_adopt(self):
        self.run_tests("adopt", remote=(ROOT / "remote.luau").read_text(), agents=ADOPT_AGENTS, managed="return {}\n", oplog="return {}\n",
                       store='local tern = require("./stub").tern\n' + (ROOT / "store.luau").read_text())

    def test_fork(self):
        self.run_tests("fork", worktrunk=FORK_WORKTRUNK, orca=FORK_ORCA, remote=FORK_REMOTE)

    def test_fork_lookup(self):
        """The newest conversation of a worktree, not a copy or a subagent's."""
        script = (ROOT / "fork.luau").read_text().split("local LOOKUP = [[\n")[1].split("\n]]")[0]
        with tempfile.TemporaryDirectory(prefix="overseer-home-") as home:
            worktree = f"{home}/work/a.b"

            def record(path, age, *lines):
                file = Path(home, path)
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text("\n".join(lines) + "\n")
                os.utime(file, (time.time() - age, time.time() - age))
                return str(file)

            def lookup(agent, path=worktree):
                return subprocess.run(["sh", "-c", script, path, agent], env={**os.environ, "HOME": home},
                                      capture_output=True, text=True, timeout=10).stdout

            claude = ".claude/projects/" + re.sub("[^A-Za-z0-9]", "-", worktree)
            record(f"{claude}/older.jsonl", 90, "{}")
            original = record(f"{claude}/original.jsonl", 60, "{}")
            copy = record(f"{claude}/copy.jsonl", 10, "{}", '{"forkedFrom":{"sessionId":"original"}}')
            self.assertEqual(lookup("claude"), original)
            os.remove(original)
            os.remove(Path(home, claude, "older.jsonl"))
            self.assertEqual(lookup("claude"), copy)

            meta = '{"payload":{"cwd":"%s","source":%s}}'
            day = ".codex/sessions/2026/12/07/rollout-2026-12-07T0"
            codex = record(f"{day}1.jsonl", 60, meta % (worktree, '"cli"'))
            record(f"{day}2.jsonl", 50, meta % (worktree, '{"subagent":{"other":"x"}}'))
            record(f"{day}3.jsonl", 40, meta % (worktree + "/elsewhere", '"cli"'))
            record(f"{day}4.jsonl", 30, '{"payload":{"cwd":"%s","forked_from_id":"1"}}' % worktree)
            self.assertEqual(lookup("codex"), codex)

            omp = record(".omp/agent/sessions/-work-a.b/1_x.jsonl", 60, "{}")
            self.assertEqual(lookup("omp"), omp)
            for agent in ("claude", "codex", "omp"):
                self.assertEqual(lookup(agent, "/elsewhere"), "")

    def test_sort(self):
        self.run_tests("sort")

    def test_remote(self):
        self.run_tests("remote")


if __name__ == "__main__":
    unittest.main()
