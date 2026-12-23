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
} }
return stub
"""
OPLOG = 'local stub = require("./stub")\nreturn { recent = function() return stub.log end }\n'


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

    def test_managed(self):
        with tempfile.TemporaryDirectory(prefix="overseer-luau-") as temp:
            temp = Path(temp)
            (temp / "stub.luau").write_text(STUB)
            (temp / "oplog.luau").write_text(OPLOG)
            (temp / "managed.luau").write_text(
                'local tern = require("./stub").tern\n' + (ROOT / "managed.luau").read_text())
            shutil.copy(ROOT / "tests" / "managed.test.luau", temp)
            result = run("luau", "managed.test.luau", cwd=temp)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
