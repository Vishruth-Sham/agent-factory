"""git's global options and `cd` must not skip the shell guard. Only feeds it strings."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from support import BIN, HARNESS, HOOKS, LIB, ROOT
GUARD = HOOKS / "guard_bash.py"


def repo(branch):
    path = Path(tempfile.mkdtemp()) / "a repo"
    git = ["git", "-C", str(path), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    subprocess.run(["git", "init", "-q", "-b", branch, str(path)], check=True)
    subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", "x"], check=True)
    return str(path)


class GuardBash(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.main, cls.side = repo("main"), repo("wt/x")

    def decision(self, command, cwd=None, guard=GUARD):
        env = {k: v for k, v in os.environ.items() if not k.startswith("AGENT")}
        payload = json.dumps({"tool_input": {"command": command}, "cwd": cwd or self.side})
        r = subprocess.run([sys.executable, str(guard)], input=payload, capture_output=True,
                           text=True, env=env, check=True)
        return json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"] if r.stdout else "allow"

    def expect_gate(self, *commands, cwd=None):
        """Refused or asked: either way it does not run unprompted."""
        for command in commands:
            self.assertIn(self.decision(command, cwd), ("ask", "deny"), command)

    def expect(self, want, *commands, cwd=None, guard=GUARD):
        for command in commands:
            self.assertEqual(self.decision(command, cwd, guard), want, command)

    def test_push_does_not_ask(self):
        # only closing a ticket asks
        self.expect("allow", "git -C /x push origin wt/x", "git push")

    def test_force_push_is_still_refused(self):
        self.expect("deny", "git push --force origin main", "git push -f")

    def test_local_destructive_commands_are_left_to_the_agent(self):
        self.expect("allow", "rm -rf build", "git reset --hard HEAD~1", "git clean -fd", "git branch -D x",
                    "git worktree remove y",
                    "sed -i s/a/b/ .claude/hooks/guard_bash.py")

    def test_rm_rf_does_not_ask(self):
        self.expect("allow", "rm -rf build", "rm -fr test-output/old", "rm -rf /private/tmp/x")

    def test_rm_on_secrets_or_protected_paths_is_refused(self):
        secret = "." + "env"
        # protected globs come from the repo the session runs in (its agentops/config)
        self.expect("deny", f"rm -rf {secret}", f"rm {secret}", "rm -rf vendor/lib",
                    "sed -i s/a/b/ vendor/x.py", "echo x > vendor/x.py", "mv vendor/a vendor/b", cwd=str(ROOT))

    def test_reading_protected_paths_is_allowed(self):
        self.expect("allow", "cat vendor/x.py", "grep -rn foo vendor", "git diff vendor/x.py")

    def test_merges_on_main_do_not_ask(self):
        self.expect("allow", "git merge wt/x", "git merge-tree --write-tree main abc", "git rebase wt/x",
                    "git cherry-pick abc", "gh pr merge 3 --merge", 'git -C "$M" merge wt/x', cwd=self.main)

    def test_closing_a_ticket_asks(self):
        self.expect("ask", "af ticket move AF-1 done", "af ticket close AF-1 --sha abc", "cd /x && af ticket close AF-1",
                    f"'{HARNESS}/bin/af' ticket move AF-1 done")
        # the old in-repo spelling still asks (a repo not yet migrated)
        self.expect("ask", "agentops/bin/ticket move AF-1 done", "agentops/bin/ticket move AF-1 done --sha abc",
                    '"/a b/agentops/bin/ticket" move AF-1 done', "cd /x && agentops/bin/ticket move AF-1 done")

    def test_other_ticket_moves_do_not_ask(self):
        self.expect("allow", "af ticket move AF-1 in-review", "af ticket comment AF-1 'move it to done later'",
                    "af ticket show AF-1")
        self.expect("allow", "agentops/bin/ticket move AF-1 in-review", "agentops/bin/ticket move AF-1 wontfix",
                    "agentops/bin/ticket comment AF-1 'move it to done later'", "agentops/bin/ticket show AF-1")

    def test_merge_on_a_side_branch_is_allowed(self):
        self.expect("allow", "git merge main", f'git -C "{self.side}" merge main')

    def test_side_branch_named_by_option_from_main_is_allowed(self):
        self.expect("allow", f'git -C "{self.side}" merge main', cwd=self.main)

    def test_deny_rules_see_through_global_options(self):
        self.expect("deny", "git -C /x add -A", "git -C /x commit -am m", "git -C /x push --force")

    def test_running_land_asks(self):
        self.expect("ask", "af land AF-1", "cd /x && af land AF-1", f"'{HARNESS}/bin/af' land AF-1",
                    "X=1 af land AF-1", "python3 -I af land AF-1")
        self.expect("ask", "agentops/bin/land AF-1", '"/a b/agentops/bin/land" AF-1',
                    "cd /x && python3 -I agentops/bin/land AF-1", "AGENT_NAME=x ./land AF-1")

    def test_dry_run_and_reading_land_are_allowed(self):
        self.expect("allow", "af land AF-1 --dry-run", f"'{HARNESS}/bin/af' land AF-1 --dry-run", "af help land")
        self.expect("allow", "agentops/bin/land AF-1 --dry-run", "cat agentops/bin/land",
                    "git add agentops/bin/land")

    def test_gate_words_inside_text_do_not_ask(self):
        cwd = str(ROOT)
        self.expect("allow", "af ticket comment AF-1 'land it, then move to done'",
                    f"cat > test-output/note.txt <<'EOF'\nmove AF-1 done\nEOF",
                    "af verify --name x -- uv run --with pytest python -m pytest tests -q",
                    "git commit -q -m \"$(cat <<'EOF'\nsubject about land\n\nTicket: AF-1\nEOF\n)\"",
                    f"'{HARNESS}/bin/af' ticket comment AF-1 'see af land'", cwd=cwd)

    def test_a_word_that_looks_like_the_heredoc_marker_does_not_skip_the_gates(self):
        self.expect("ask", "cat < HEREDOC_x; af ticket move AF-1 done", "cat < HEREDOC_0; af land AF-1",
                    "cat < HEREDOC_0; agentops/bin/land AF-1")

    def test_a_crashing_guard_asks_instead_of_letting_the_command_run(self):
        project = Path(tempfile.mkdtemp())
        shutil.copytree(HOOKS, project / "hooks")
        shutil.copytree(LIB, project / "lib")
        (project / "hooks" / "shell_lines.py").write_text("raise RuntimeError('broken')\n")
        self.expect("ask", "ls", "gh pr merge 5", guard=project / "hooks" / "guard_bash.py")

    def test_wrapped_land_asks(self):
        self.expect("ask", "timeout 60 af land AF-1", "nice af land AF-1 --dry-run", "echo AF-1 | xargs af land",
                    "echo $(af land AF-1)", "af land AF-1 --dry-run --dry", "af land AF-1 AF-2 --dry-run")
        self.expect("ask", "timeout 60 agentops/bin/land AF-1", "nice agentops/bin/land AF-1 --dry-run",
                    "echo AF-1 | xargs agentops/bin/land", "cat agentops/bin/land | python3 - AF-1",
                    "echo $(agentops/bin/land AF-1)", "agentops/bin/land AF-1 --dry-run --dry",
                    "agentops/bin/land AF-1 AF-2 --dry-run")

    def test_plain_dry_run_with_redirect_is_allowed(self):
        self.expect("allow", "af land AF-1 --dry-run 2>&1")
        self.expect("allow", "agentops/bin/land AF-1 --dry-run 2>&1", "grep -n land WORKLOG.md | sort")

    def test_an_af_that_is_not_agent_factorys_is_refused(self):
        fake = Path(self.side) / "af"
        fake.write_text("#!/bin/sh\n")
        self.expect("deny", "./af land AF-1", f"'{fake}' ticket close AF-1", "bin/af status",
                    "python3 ./af land AF-1", cwd=self.side)
        self.expect("allow", "af status", f"'{HARNESS}/bin/af' status", "cat ./af", cwd=self.side)

    def test_read_only_git_still_allowed(self):
        self.expect("allow", "git -C /x status", 'git -C "$M" log --oneline -3')


if __name__ == "__main__":
    unittest.main()
