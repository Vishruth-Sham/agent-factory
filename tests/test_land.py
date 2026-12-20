"""land's order of steps and its stops. A fake shell stands in for git, gh and verify."""
import os
import subprocess
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from support import BIN, HARNESS, HOOKS, LIB, ROOT

loader = SourceFileLoader("bin_land", str(BIN / "land"))
land = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(land)

SHA = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"], capture_output=True,
                     text=True, check=True).stdout.strip()
RESULT = "VERIFY RESULT: executed=3 passed=3 failed=0 skipped=0 exit=0"
HANDOFF = (f"TICKET: AF-1\nCOMMIT: {SHA}\nVERIFY: af verify --name x -- python -m pytest -v\n"
           f"RESULT: {RESULT}\n")
TICKET = {"key": "AF-1", "assignee": "eng-x", "status": "in-review", "title": "Do it"}


class FakeShell:
    def __init__(self, merged=False, merge_works=True, merge_exit=0, result=RESULT, ticket_exit=0,
                 files="src/a.py\n", land_merged=True, ahead=""):
        self.calls, self.files = [], files
        self.land_merged, self.ahead = land_merged, ahead
        self.merged, self.merge_works, self.merge_exit = merged, merge_works, merge_exit
        self.result, self.ticket_exit = result, ticket_exit

    def __call__(self, cmd, check=True):
        self.calls.append(" ".join(cmd))
        text, code = self.calls[-1], 0
        out = ""
        if text.startswith("af verify"):
            out = self.result
        elif text.startswith("git diff"):
            out = self.files
        elif text.startswith("git log --merges"):
            out = f"m1 base1 {SHA}\tMerge AF-1: Do it\n" if self.land_merged else ""
        elif text.startswith("git log"):
            out = self.ahead
        elif "--abbrev-ref" in text:
            out = "main\n"
        elif text.startswith("git merge-base") and text.endswith(f"{SHA} origin/main"):
            code = 0 if self.merged else 1
        elif text.startswith("gh pr create"):
            out = "https://example.invalid/pr/1"
        elif text.startswith("gh pr merge"):
            self.merged, code = self.merge_works, self.merge_exit
        elif text.startswith("af ticket move"):
            code = self.ticket_exit
        return subprocess.CompletedProcess(cmd, code, out, "")

    def ran(self, prefix):
        return any(call.startswith(prefix) for call in self.calls)


def run(sh, dry_run=False, owns=lambda who, f: True, ticket=TICKET, handoff=HANDOFF,
        is_protected=lambda f: f.startswith("vendor/")):
    return land.land(ticket, handoff, sh, owns, "Ticket: AF-1", dry_run, is_protected)


class Land(unittest.TestCase):
    def setUp(self):
        # The code is outside the repo: it finds the repo (and the handed-off commit) from AGENTOPS_MAIN.
        patcher = mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(ROOT)})
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_dry_run_pushes_nothing(self):
        sh = FakeShell()
        self.assertIn("Nothing pushed", run(sh, dry_run=True))
        self.assertFalse(sh.ran("git push") or sh.ran("gh ") or sh.ran("af ticket"))

    def test_real_run_goes_main_branch_pr_merge_close(self):
        sh = FakeShell()
        self.assertIn("Merged AF-1: Do it", run(sh))
        steps = ["af verify", "git diff", "git push origin main", f"git push origin {SHA}:refs/heads/pr/AF-1",
                 "gh pr create", "gh pr merge", "git merge --ff-only", "af ticket move AF-1 done"]
        where = [next(i for i, call in enumerate(sh.calls) if call.startswith(s)) for s in steps]
        self.assertEqual(where, sorted(where))

    def test_different_counts_stop_before_any_push(self):
        sh = FakeShell(result="VERIFY RESULT: executed=2 passed=2 failed=0 skipped=0 exit=0")
        with self.assertRaises(land.Stop):
            run(sh)
        self.assertFalse(sh.ran("git push"))

    def test_foreign_file_stops_before_any_push(self):
        sh = FakeShell()
        with self.assertRaisesRegex(land.Stop, "does not own: src/a.py"):
            run(sh, owns=lambda who, f: False)
        self.assertFalse(sh.ran("git push"))

    def test_engineer_commit_touching_the_harness_stops(self):
        sh = FakeShell(files=".claude/hooks/guard_bash.py\n")
        with self.assertRaisesRegex(land.Stop, "does not own"):
            run(sh)
        self.assertFalse(sh.ran("git push"))

    def test_commit_touching_a_protected_path_stops(self):
        sh = FakeShell(files="src/a.py\nvendor/lib.py\n")
        with self.assertRaisesRegex(land.Stop, "protected paths .*vendor/lib.py"):
            run(sh)
        self.assertFalse(sh.ran("git push"))

    def test_renames_are_listed_in_full(self):
        run(FakeShell(), dry_run=True)
        sh = FakeShell()
        run(sh, dry_run=True)
        self.assertTrue(any("--no-renames" in call for call in sh.calls if call.startswith("git diff")))

    def test_the_handoff_reruns_through_verify_at_the_commit_and_on_main(self):
        sh = FakeShell()
        run(sh)
        runs = [call for call in sh.calls if "af verify" in call]
        self.assertEqual(len(runs), 2)  # at the commit, and on main when the ticket closes
        self.assertIn(f"--at {SHA}", runs[0])

    def test_any_other_prefix_is_refused(self):
        for prefix in ("./wrapper af verify", "sh -c af verify", "env X=1 af verify"):
            other = HANDOFF.replace("VERIFY: af verify", f"VERIFY: {prefix}")
            sh = FakeShell()
            with self.assertRaises(land.Stop):
                run(sh, handoff=other)
            self.assertEqual(sh.calls, [], prefix)

    def test_ticket_not_in_review_is_refused(self):
        with self.assertRaises(land.Stop):
            run(FakeShell(), ticket={**TICKET, "status": "in-progress"})

    def test_unmerged_pr_leaves_ticket_open(self):
        sh = FakeShell(merge_works=False, merge_exit=1)
        with self.assertRaisesRegex(land.Stop, "PR not merged"):
            run(sh)
        self.assertFalse(sh.ran("af ticket"))

    def test_lost_merge_reply_is_checked_not_trusted(self):
        self.assertIn("Merged", run(FakeShell(merge_exit=1)))

    def test_rerun_after_merge_only_closes(self):
        sh = FakeShell(merged=True)
        self.assertIn("already merged", run(sh))
        self.assertFalse(sh.ran("git push") or sh.ran("gh "))

    def test_red_after_merge_is_loud(self):
        with self.assertRaisesRegex(land.Stop, "MERGED, but"):
            run(FakeShell(ticket_exit=1))

    def test_the_tickets_verify_must_match_the_handoff(self):
        sh = FakeShell()
        with self.assertRaisesRegex(land.Stop, "not the ticket's verify"):
            run(sh, ticket={**TICKET, "verify": "python -m pytest tests/unit"})
        self.assertFalse(sh.ran("af verify"))
        self.assertIn("Merged", run(FakeShell(), ticket={**TICKET, "verify": "python -m pytest -v"}))
        self.assertIn("Merged", run(FakeShell(), ticket={
            **TICKET, "verify": "af verify --name AF-1 --at abc -- python -m pytest -v"}))

    def test_zero_tests_is_not_a_pass(self):
        zero = "VERIFY RESULT: executed=0 passed=0 failed=0 skipped=0 exit=0"
        with self.assertRaisesRegex(land.Stop, "no tests"):
            run(FakeShell(result=zero), handoff=HANDOFF.replace(RESULT, zero))

    def test_a_commit_pushed_to_main_without_land_is_not_closed(self):
        sh = FakeShell(merged=True, land_merged=False)
        with self.assertRaisesRegex(land.Stop, "not through a land"):
            run(sh)
        self.assertFalse(sh.ran("af ticket"))

    def test_already_merged_still_checks_ownership(self):
        with self.assertRaisesRegex(land.Stop, "does not own"):
            run(FakeShell(merged=True), owns=lambda who, f: False)

    def test_local_main_ahead_with_code_is_not_pushed(self):
        sh = FakeShell(ahead="c1\n", files="src/a.py\n")
        with self.assertRaisesRegex(land.Stop, "not records"):
            run(sh)
        self.assertFalse(sh.ran("git push"))

    def test_settings_come_from_the_committed_main(self):
        calls = []

        def sh(cmd, check=True):
            calls.append(cmd)
            if cmd[:2] == ["git", "show"] and cmd[2].endswith("agentops/ownership.tsv"):
                return subprocess.CompletedProcess(cmd, 0, "eng-*\tsrc/*\n", "")
            if cmd[:2] == ["git", "show"] and cmd[2].endswith("agentops/config"):
                return subprocess.CompletedProcess(cmd, 0, "protected = vendor/*\n", "")
            return subprocess.CompletedProcess(cmd, 0, "", "")
        owns, is_protected = land.committed_settings(sh)
        self.assertTrue(owns("eng-x", "src/a.py"))
        self.assertFalse(owns("eng-x", "docs/a.md"))
        self.assertTrue(is_protected("vendor/x.py"))
        self.assertIn(["git", "show", "origin/main:agentops/ownership.tsv"], calls)


if __name__ == "__main__":
    unittest.main()
