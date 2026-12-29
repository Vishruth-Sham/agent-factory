"""Starting agents in a new repo: no git yet, no commits yet, and Claude Code's trust question."""
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

from support import BIN, FACTORY, LIB

sys.path.insert(0, str(LIB))
import screen  # noqa: E402

PROMPTS = FACTORY / "tests" / "fixtures" / "claude-prompts"

# Stands in for Claude Code: shows a captured screen; an Enter answers "No, exit", as the real one does.
FAKE = """#!/bin/sh
cat "$FAKE_SCREEN"
read -r _
exit 1
"""


class TrustScreen(unittest.TestCase):
    def test_both_forms_are_seen_and_other_prompts_are_not(self):
        for name in ("trust-folder.txt", "trust-worktree.txt"):
            self.assertTrue(screen.asks_trust((PROMPTS / name).read_text()), name)
        for name in ("prompt-bash.txt", "prompt-edit.txt", "prompt-hook-ask.txt", "after-deny.txt"):
            self.assertFalse(screen.asks_trust((PROMPTS / name).read_text()), name)

    def test_an_answered_question_scrolled_up_does_not_count(self):
        shown = (PROMPTS / "trust-folder.txt").read_text() + "\n".join(f"line {i}" for i in range(8))
        self.assertFalse(screen.asks_trust(shown))


class NewRepo(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="af-new-"))
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.repo = self.tmp / "shop"
        self.repo.mkdir()
        fake = self.tmp / "bin"
        fake.mkdir()
        (fake / "claude").write_text(FAKE)
        (fake / "claude").chmod(0o755)
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith(("AGENT", "TMUX")) and k != "AF_HUMAN_TOKEN"}
        self.env.update(TMUX_TMPDIR=str(self.tmp), PATH=f"{fake}{os.pathsep}{os.environ['PATH']}",
                        FAKE_SCREEN=str(PROMPTS / "trust-folder.txt"),
                        GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid",
                        GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, env=self.env, capture_output=True, text=True)

    def af(self, *args):
        return subprocess.run([sys.executable, str(BIN / "af"), *args], cwd=self.repo, env=self.env,
                              capture_output=True, text=True)

    def test_init_can_make_the_folder_a_git_repo(self):
        refused = self.af("init", ".")
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("--git", refused.stderr)
        self.assertFalse((self.repo / ".git").exists())
        done = self.af("init", ".", "--git")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue((self.repo / "agentops" / "config").exists())
        self.assertEqual(self.git("symbolic-ref", "--short", "HEAD").stdout.strip(), "main")

    def test_init_uses_the_branch_the_repo_is_on(self):
        for branch, line in (("master", "main_branch = master"), ("main", "main_branch = main")):
            shutil.rmtree(self.repo)
            self.repo.mkdir()
            self.git("init", "-q", "-b", branch)
            self.af("init", ".")
            self.assertIn(line, (self.repo / "agentops" / "config").read_text().splitlines())

    @unittest.skipUnless(shutil.which("tmux"), "tmux not installed")
    def test_agents_start_and_say_what_they_wait_for(self):
        self.addCleanup(subprocess.run, ["tmux", "kill-server"], env=self.env, capture_output=True)
        self.git("init", "-q", "-b", "main")
        self.af("init", ".")
        (self.repo / "draft.txt").write_text("mine\n")
        self.git("add", "draft.txt")

        # no commits: the engineer gets a worktree from an empty first commit; staged files stay staged
        eng = self.af("start", "eng-api")
        self.assertEqual(eng.returncode, 0, eng.stderr)
        self.assertIn("empty first commit", eng.stdout)
        self.assertIn("trust this folder", eng.stdout)
        self.assertTrue((self.repo / ".worktrees" / "eng-api").is_dir())
        self.assertEqual(self.git("rev-list", "--count", "main").stdout.strip(), "1")
        self.assertEqual(self.git("ls-tree", "main").stdout, "")
        self.assertIn("A  draft.txt", self.git("status", "--short").stdout)

        # the dashboard shows the question, a message does not answer it, and `up` is not an error
        self.af("start", "lead")
        table = self.af("status", "--needs-me").stdout
        self.assertIn("lead", table)
        self.assertIn("eng-api", table)
        self.assertIn("do you trust this folder?", table)
        self.assertIn("queued", self.af("msg", "lead", "hello").stdout)
        up = self.af("up")
        self.assertEqual(up.returncode, 0, up.stderr)

        # "No, exit" ends it before it registers; resume starts it again, under the same role
        pane = subprocess.run(["tmux", "list-panes", "-a", "-F", "#{@name} #{pane_id}"], env=self.env,
                              capture_output=True, text=True).stdout.split("eng-api ")[1].split()[0]
        subprocess.run(["tmux", "send-keys", "-t", pane, "Enter"], env=self.env, check=True)
        for _ in range(50):
            again = self.af("resume", "eng-api")
            if again.returncode == 0:
                break
            time.sleep(0.1)
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("started eng-api (engineer", again.stdout)


if __name__ == "__main__":
    unittest.main()
