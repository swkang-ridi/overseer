"""Real Git/Worktrunk lifecycle tests; all repositories and approvals are temporary."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


HELPER = Path(__file__).resolve().parents[1] / "worktree-operation.sh"
WT = shutil.which("wt")


@unittest.skipUnless(WT, "Worktrunk must be installed")
class WorktreeOperationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="overseer-operation-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.repo = self.root / "repo space é's"
        self.repo.mkdir()
        home = self.root / "home"
        config = home / ".config" / "worktrunk"
        config.mkdir(parents=True)
        self.approvals = config / "approvals.toml"
        self.env = {
            **{key: value for key, value in os.environ.items() if not key.startswith(("GIT_", "WORKTRUNK_"))},
            "HOME": str(home),
            "XDG_CONFIG_HOME": str(home / ".config"),
            "WORKTRUNK_CONFIG_PATH": str(config / "config.toml"),
            "WORKTRUNK_SYSTEM_CONFIG_PATH": str(config / "system.toml"),
            "WORKTRUNK_PROJECT_CONFIG_PATH": ".config/wt.toml",
            "WORKTRUNK_WORKTREE_PATH": str(self.root / "created-{{ branch | sanitize }}"),
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Overseer test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Overseer test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }
        self.git("init", "-b", "master")
        (self.repo / "tracked.txt").write_text("original\n")
        (self.repo / ".gitignore").write_text(".env\n")
        self.git("add", ".")
        self.git("commit", "-m", "base")

    def run_command(self, *args, check=True, cwd=None):
        result = subprocess.run(
            [str(arg) for arg in args], cwd=cwd or self.repo, env=self.env,
            input="", capture_output=True, text=True, timeout=30,
        )
        if check:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def git(self, *args, cwd=None):
        return self.run_command("git", *args, cwd=cwd).stdout.strip()

    def worktree(self, branch="feature/é'$literal;quote"):
        path = self.root / "linked é's $literal"
        self.git("worktree", "add", "-b", branch, str(path))
        return path, branch

    def operation(self, mode, target, option):
        return self.run_command(
            "/bin/bash", HELPER, mode, WT, self.repo, target, option,
            self.root / "completion.status", check=False,
        )

    def test_project_path_applies_only_to_new_overseer_checkouts(self):
        old = self.operation("create", "markdown", "master")
        self.assertEqual(old.returncode, 0, old.stdout + old.stderr)
        old_path = self.root / "created-markdown"
        new_root = self.root / "overseer worktrees"
        self.git("config", "--local", "overseer.worktree-path", str(new_root / "{{ branch | sanitize }}"))

        created = self.operation("create", "new-topic", "master")
        self.assertEqual(created.returncode, 0, created.stdout + created.stderr)
        self.git("branch", "existing-topic")
        switched = self.operation("switch", "existing-topic", "")
        self.assertEqual(switched.returncode, 0, switched.stdout + switched.stderr)
        self.run_command(WT, "switch", "--create", "outside", "--no-cd", "--base", "master")

        for path, branch in (
            (old_path, "markdown"),
            (new_root / "new-topic", "new-topic"),
            (new_root / "existing-topic", "existing-topic"),
            (self.root / "created-outside", "outside"),
        ):
            self.assertEqual(self.git("rev-parse", "--show-toplevel", cwd=path), str(path))
            self.assertEqual(self.git("branch", "--show-current", cwd=path), branch)

    def hook(self, command):
        (self.repo / ".config").mkdir()
        (self.repo / ".config" / "wt.toml").write_text(
            "pre-remove = " + json.dumps(command) + "\n"
        )
        self.git("add", ".config/wt.toml")
        self.git("commit", "-m", "fixture removal hook")
        # Only these generated fixture commands are trusted; product commands
        # retain their interactive approval prompts.
        self.git("remote", "add", "origin", "https://github.com/overseer-tests/fixture.git")
        self.approvals.write_text(
            '[projects."github.com/overseer-tests/fixture"]\n'
            "approved-commands = [" + json.dumps(command) + "]\n"
        )

    def test_running_helper_publishes_its_pid_until_the_receipt_is_written(self):
        # Overseer must not report failure while this PID is alive, even if
        # Tern stops reporting the operation's terminal.
        release = self.repo / ".git" / "release"
        self.hook('while [ ! -e "$(git rev-parse --git-common-dir)/release" ]; do sleep 0.05; done')
        path, branch = self.worktree()
        receipt = self.root / "completion.status"
        pid_file = self.root / "completion.status.pid"
        helper = subprocess.Popen(
            ["/bin/bash", str(HELPER), "remove", WT, str(self.repo), str(path), branch, str(receipt)],
            cwd=self.repo, env=self.env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        self.addCleanup(lambda: helper.poll() is None and helper.kill())
        deadline = time.monotonic() + 15
        while not pid_file.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(pid_file.read_text().strip(), str(helper.pid))
        self.assertFalse(receipt.exists())
        release.touch()
        output, _ = helper.communicate(timeout=30)
        self.assertEqual(helper.returncode, 0, output)
        self.assertEqual(receipt.read_text(), "0\n")
        self.assertFalse(pid_file.exists())

    def test_removal_runs_hook_keeps_unmerged_branch_and_deletes_ignored_files(self):
        self.hook('printf removed > "$(git rev-parse --git-common-dir)/removed-marker"')
        path, branch = self.worktree()
        (path / "tracked.txt").write_text("unmerged work\n")
        self.git("add", "tracked.txt", cwd=path)
        self.git("commit", "-m", "unmerged", cwd=path)
        commit = self.git("rev-parse", "HEAD", cwd=path)
        (path / ".env").write_text("ignored fixture\n")
        result = self.operation("remove", path, branch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.git("rev-parse", branch), commit)
        self.assertEqual((self.repo / ".git" / "removed-marker").read_text(), "removed")

    def test_creation_checks_out_files_in_parallel_unless_configured(self):
        hook = self.repo / ".git" / "hooks" / "post-checkout"
        hook.parent.mkdir(exist_ok=True)
        hook.write_text("#!/bin/sh\ngit config --get checkout.workers > workers.txt\n")
        hook.chmod(0o755)
        for branch, configured, expected in (("a", None, "8"), ("b", "2", "2")):
            if configured:
                self.git("config", "checkout.workers", configured)
            result = self.operation("create", branch, "master")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual((self.root / f"created-{branch}" / "workers.txt").read_text().strip(), expected)

    def test_failed_pre_remove_hook_preserves_worktree(self):
        self.hook("exit 23")
        path, branch = self.worktree()
        result = self.operation("remove", path, branch)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((path / "tracked.txt").read_text(), "original\n")
        self.assertEqual(self.git("branch", "--show-current", cwd=path), branch)

    def test_staged_changes_are_not_deleted(self):
        path, branch = self.worktree()
        (path / "tracked.txt").write_text("staged work\n")
        self.git("add", "tracked.txt", cwd=path)
        result = self.operation("remove", path, branch)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((path / "tracked.txt").read_text(), "staged work\n")

    def test_untracked_files_are_not_deleted(self):
        path, branch = self.worktree()
        (path / "untracked.txt").write_text("unsaved work\n")
        result = self.operation("remove", path, branch)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((path / "untracked.txt").read_text(), "unsaved work\n")

    def test_forced_removal_deletes_uncommitted_work_but_keeps_branch(self):
        path, branch = self.worktree()
        (path / "tracked.txt").write_text("unsaved edit\n")
        (path / "untracked.txt").write_text("unsaved work\n")
        head = self.git("rev-parse", "HEAD", cwd=path)
        result = self.operation("force-remove", path, branch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.git("rev-parse", branch), head)
        self.assertEqual((self.repo / "tracked.txt").read_text(), "original\n")

    def test_removal_with_branch_deletes_merged_branch_and_keeps_unmerged(self):
        merged_path, merged = self.worktree("merged-branch")
        result = self.operation("remove-with-branch", merged_path, merged)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(merged_path.exists())
        self.assertEqual(self.git("branch", "--list", merged), "")
        path, branch = self.worktree()
        (path / "tracked.txt").write_text("unmerged work\n")
        self.git("commit", "-am", "unmerged", cwd=path)
        commit = self.git("rev-parse", "HEAD", cwd=path)
        result = self.operation("remove-with-branch", path, branch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.git("rev-parse", branch), commit)

    def test_removal_in_a_partial_clone_downloads_nothing(self):
        # A squash merge whose file changed again: only old file contents could
        # tell that the branch is merged.
        def append(name, line):
            with open(self.repo / name, "a") as file:
                file.write(line + "\n")
            self.git("add", name)
            self.git("commit", "-m", f"{name}: {line}")

        for name in ("one.txt", "two.txt", "other.txt"):
            append(name, "\n".join(map(str, range(40))))
        self.git("switch", "-c", "squashed")
        append("one.txt", "branch")
        append("two.txt", "branch")
        self.git("switch", "master")
        for index in range(3):
            append("other.txt", f"before {index}")
        self.git("merge", "--squash", "squashed")
        self.git("commit", "-m", "squash")
        append("one.txt", "after")
        # Served from a plain path: over a quoted one, Git ignores the filter.
        source = self.root / "source.git"
        self.git("clone", "--bare", str(self.repo), str(source))
        self.repo = self.root / "partial"
        self.git("config", "uploadpack.allowFilter", "true", cwd=source)
        self.git("config", "uploadpack.allowAnySHA1InWant", "true", cwd=source)
        self.run_command("git", "clone", "--filter=blob:none", f"file://{source}", self.repo, cwd=self.root)
        target = self.root / "squashed"
        self.git("worktree", "add", str(target), "squashed")
        self.assertIn("?", self.git("rev-list", "--objects", "--all", "--missing=print"))
        packs = self.repo / ".git" / "objects" / "pack"
        before = len(list(packs.glob("*.promisor")))
        result = self.operation("remove-with-branch", target, "squashed")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(target.exists())
        self.assertEqual(len(list(packs.glob("*.promisor"))), before)
        self.assertNotEqual(self.git("branch", "--list", "squashed"), "")

    def failing_wt(self, before):
        # Worktrunk that ends in an error, as when its merge check can't read a file.
        script = self.root / "failing-wt"
        script.write_text(f"#!/bin/bash\n{before}\nexit 5\n")
        script.chmod(0o755)
        return script

    def test_removal_counts_as_done_when_only_the_branch_check_fails(self):
        path, branch = self.worktree()
        wt = self.failing_wt(f'"{WT}" "$@"')
        receipt = self.root / "completion.status"
        result = self.run_command(
            "/bin/bash", HELPER, "remove-with-branch", wt, self.repo, path, branch, receipt, check=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(receipt.read_text(), "0\n")
        self.assertFalse(path.exists())
        self.assertIn("exit 5", result.stderr)

    def test_removal_that_leaves_the_worktree_registered_fails(self):
        path, branch = self.worktree()
        wt = self.failing_wt(f"mv '{self.root}'/linked* '{self.root}/elsewhere'")
        result = self.run_command(
            "/bin/bash", HELPER, "remove-with-branch", wt, self.repo, path, branch,
            self.root / "completion.status", check=False)
        self.assertEqual(result.returncode, 5, result.stdout + result.stderr)

    def test_forced_removal_with_branch_deletes_merged_branch(self):
        path, branch = self.worktree("merged-branch")
        (path / "untracked.txt").write_text("unsaved work\n")
        result = self.operation("force-remove-with-branch", path, branch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.git("branch", "--list", branch), "")

    def test_forced_removal_still_refuses_primary_checkout_and_changed_branch(self):
        (self.repo / "tracked.txt").write_text("primary edit\n")
        result = self.operation("force-remove", self.repo, "master")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.repo / "tracked.txt").read_text(), "primary edit\n")
        path, branch = self.worktree()
        (path / "untracked.txt").write_text("unsaved work\n")
        self.git("switch", "-c", "changed-after-confirmation", cwd=path)
        result = self.operation("force-remove", path, branch)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((path / "untracked.txt").read_text(), "unsaved work\n")

    def test_primary_checkout_is_not_deleted(self):
        result = self.operation("remove", self.repo, "master")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.git("branch", "--show-current"), "master")
        self.assertEqual((self.repo / "tracked.txt").read_text(), "original\n")

    def test_replaced_target_from_another_repository_is_not_deleted(self):
        foreign = self.root / "foreign"
        self.git("clone", "--no-hardlinks", str(self.repo), str(foreign))
        target = self.root / "foreign-linked"
        self.git("worktree", "add", "-b", "foreign-branch", str(target), cwd=foreign)
        result = self.operation("remove", target, "foreign-branch")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((target / "tracked.txt").read_text(), "original\n")
        self.assertEqual(self.git("branch", "--show-current", cwd=target), "foreign-branch")

    def test_branch_change_after_confirmation_is_not_deleted(self):
        path, branch = self.worktree()
        self.git("branch", "-m", "changed-after-confirmation", cwd=path)
        result = self.operation("remove", path, branch)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.git("branch", "--show-current", cwd=path), "changed-after-confirmation")

    def test_detached_worktree_can_be_removed_without_deleting_branches(self):
        path = self.root / "detached"
        self.git("worktree", "add", "--detach", str(path), "master")
        master = self.git("rev-parse", "master")
        result = self.operation("remove", path, "")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual(self.git("rev-parse", "master"), master)

    def test_creation_uses_selected_base_and_literal_branch(self):
        self.git("branch", "selected-base")
        (self.repo / "tracked.txt").write_text("newer master\n")
        self.git("commit", "-am", "advance master")
        branch = "feature/é'$literal;quote"
        result = self.operation("create", branch, "selected-base")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.git("rev-parse", branch), self.git("rev-parse", "selected-base"))
        self.assertNotEqual(self.git("rev-parse", branch), self.git("rev-parse", "master"))
        self.assertIn("branch refs/heads/" + branch, self.git("worktree", "list", "--porcelain"))

    def test_switch_opens_local_branch_without_moving_it(self):
        branch = "feature/é'$literal;quote"
        self.git("branch", branch)
        tip = self.git("rev-parse", branch)
        (self.repo / "tracked.txt").write_text("newer master\n")
        self.git("commit", "-am", "advance master")
        result = self.operation("switch", branch, "")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.git("rev-parse", branch), tip)
        self.assertIn("branch refs/heads/" + branch, self.git("worktree", "list", "--porcelain"))
        self.assertEqual((self.root / "completion.status").read_text(), "0\n")

    def test_switch_tracks_the_chosen_remote_when_several_have_the_branch(self):
        # Git's own guess refuses a name two remotes share; the chosen one wins.
        branch = "review/their-work"
        for remote in ("origin", "upstream"):
            bare = self.root / (remote + ".git")
            self.git("init", "--bare", "-b", "master", str(bare))
            self.git("remote", "add", remote, str(bare))
        self.git("checkout", "-b", branch)
        (self.repo / "tracked.txt").write_text("their change\n")
        self.git("commit", "-am", "their change")
        self.git("push", "upstream", branch)
        self.git("checkout", "master")
        self.git("push", "origin", "master", "master:" + branch)
        self.git("branch", "-D", branch)
        self.git("fetch", "--all")
        result = self.operation("switch", branch, "upstream/" + branch)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.git("rev-parse", "--abbrev-ref", branch + "@{upstream}"), "upstream/" + branch)
        self.assertEqual(self.git("rev-parse", branch), self.git("rev-parse", "upstream/" + branch))
        self.assertIn("branch refs/heads/" + branch, self.git("worktree", "list", "--porcelain"))

    def test_pull_request_mode_takes_only_a_number(self):
        result = self.operation("pull-request", "1;touch injected", "")
        self.assertEqual(result.returncode, 64, result.stdout + result.stderr)
        self.assertFalse((self.repo / "injected").exists())
        self.assertEqual(len(self.git("worktree", "list", "--porcelain").split("\n\n")), 1)


if __name__ == "__main__":
    unittest.main()
