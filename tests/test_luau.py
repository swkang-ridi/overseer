"""Checks the Luau sources load, and runs the Luau tests. Needs `brew install luau`."""
from pathlib import Path
import shutil
import subprocess
import tempfile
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
ADOPT_AGENTS = """
return {
	snapshot = function(cx) return cx.seen end,
	runsAgent = function(line) return string.match(line, "^%S*claude") ~= nil end,
}
"""

LINEAGE_WORKTRUNK = """
local stub = require("./stub")
stub.sets, stub.held = {}, {}
stub.tern.log = { warn = function() end }
return { PARENT_KEY = "overseer-parent", set_var = function(_project, branch, _key, value, done)
	local function answer()
		if not stub.fail then table.insert(stub.sets, branch .. "=" .. value) end
		done(not stub.fail, "locked", "cx")
	end
	if stub.hold then table.insert(stub.held, answer) else answer() end
end }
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

    def test_adopt(self):
        self.run_tests("adopt", remote=(ROOT / "remote.luau").read_text(), agents=ADOPT_AGENTS, managed="return {}\n", oplog="return {}\n",
                       store='local tern = require("./stub").tern\n' + (ROOT / "store.luau").read_text())

    def test_gone(self):
        self.run_tests("gone", remote=(ROOT / "remote.luau").read_text(), oplog="return { write = function() end }\n",
                       store='local tern = require("./stub").tern\n' + (ROOT / "store.luau").read_text())

    def test_lineage(self):
        self.run_tests("lineage", worktrunk=LINEAGE_WORKTRUNK, oplog="return { write = function() end }\n")

    def test_pulls(self):
        self.run_tests("pulls")

    def test_sort(self):
        self.run_tests("sort")

    def test_groups(self):
        self.run_tests("groups", prefs="return {}\n",
                       store='local tern = require("./stub").tern\n' + (ROOT / "store.luau").read_text())

    def test_remote(self):
        self.run_tests("remote")


if __name__ == "__main__":
    unittest.main()
