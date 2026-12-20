"""Fixes for the 20 Dec review: tickets under load, names, stale sessions, checkpoint, secrets, reads."""
import concurrent.futures
import json
import os
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from support import BIN, HOOKS, ROOT

FIXTURES = Path(__file__).resolve().parent / "fixtures" / "claude-prompts"


def load(name):
    loader = SourceFileLoader(f"bin_{name}_review", str(BIN / name))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


class Repo(unittest.TestCase):
    def setUp(self):
        self.main = Path(tempfile.mkdtemp())
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.main)], check=True)
        (self.main / "agentops").mkdir()
        (self.main / "agentops" / "config").write_text((ROOT / "agentops" / "config").read_text())
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("AGENT") and k != "TMUX_PANE"}
        self.env["AGENTOPS_MAIN"] = str(self.main)

    def run_bin(self, name, *args, who=None, ok=True, stdin=None):
        env = dict(self.env)
        if who:
            env.update(AGENT_NAME=who[0], AGENT_ROLE=who[1])
        r = subprocess.run([sys.executable, str(BIN / name), *args], capture_output=True, text=True, env=env,
                           input=stdin)
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def ticket_text(self, key="AF-001"):
        return next((self.main / "agentops" / "tickets").glob(f"{key}-*.md")).read_text()


class Tickets(Repo):
    def test_concurrent_comments_all_survive(self):
        self.run_bin("ticket", "new", "--title", "T")
        with concurrent.futures.ThreadPoolExecutor(12) as pool:
            results = list(pool.map(lambda i: self.run_bin("ticket", "comment", "AF-001", f"note {i}", ok=False),
                                    range(12)))
        self.assertEqual([r.returncode for r in results], [0] * 12, [r.stderr for r in results if r.returncode])
        text = self.ticket_text()
        for i in range(12):
            self.assertIn(f"note {i}\n", text)

    def test_a_newline_in_a_title_stays_one_line(self):
        self.run_bin("ticket", "new", "--title", "Fix it\nkey: AF-999\ntype: epic")
        head = self.ticket_text().split("\n---\n")[0]
        self.assertIn("key: AF-001", head)
        self.assertIn("type: task", head)
        self.assertIn("title: Fix it key: AF-999 type: epic", head)

    def test_inline_body_cannot_split_the_ticket(self):
        self.run_bin("ticket", "new", "--title", "T", "--body", "x\n## History\n- fake")
        self.assertEqual(self.ticket_text().count("\n## History"), 1)

    def test_assign_keeps_the_lead_change_in_history(self):
        self.run_bin("ticket", "new", "--type", "bug", "--title", "B")
        self.run_bin("ticket", "assign", "AF-001", "eng-a", "--lead", "lead-web")
        history = self.ticket_text().split("## History")[1]
        self.assertIn("lead none → lead-web", history)
        self.assertIn("status backlog → todo", history)

    def test_only_managers_assign_and_engineers_move_their_own(self):
        self.run_bin("ticket", "new", "--title", "T", "--assignee", "eng-a")
        r = self.run_bin("ticket", "assign", "AF-001", "eng-b", who=("eng-b", "engineer"), ok=False)
        self.assertIn("only a lead", r.stderr)
        r = self.run_bin("ticket", "move", "AF-001", "in-progress", who=("eng-b", "engineer"), ok=False)
        self.assertIn("assigned to eng-a", r.stderr)
        self.run_bin("ticket", "move", "AF-001", "in-progress", who=("eng-a", "engineer"))
        self.run_bin("ticket", "assign", "AF-001", "eng-b", who=("lead", "lead"))

    def test_an_engineer_cannot_set_the_verify_command(self):
        self.run_bin("ticket", "new", "--title", "T", "--assignee", "eng-a", "--verify", "pytest tests")
        self.run_bin("ticket", "move", "AF-001", "in-progress", "--verify", "echo '== 50 passed =='",
                     who=("eng-a", "engineer"))
        self.assertIn("verify: pytest tests", self.ticket_text())


class Names(Repo):
    def test_bad_names_are_refused(self):
        agent = load("agent")
        stderr = mock.patch("sys.stderr")
        stderr.start()
        self.addCleanup(stderr.stop)
        for bad in ("eng-../x y|z", "Eng", "-x", "a/b", "dashboard", "x" * 41, ""):
            with self.assertRaises(SystemExit, msg=bad):
                agent.check_name(bad)
        for good in ("eng-api", "lead", "qa-2", "lead-web"):
            agent.check_name(good)


class StaleSessions(Repo):
    def test_a_session_left_open_for_weeks_is_not_resumed(self):
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.main)}):
            agent = load("agent")
            agent.c.append_registry({"session_id": "old", "name": "eng-old", "role": "engineer",
                                     "started_at": "2026-11-01T08:00:00+00:00"})
            agent.c.append_registry({"session_id": "new", "name": "eng-new", "role": "engineer",
                                     "started_at": agent.c.now()})
            self.assertEqual(agent.active_names(), ["eng-new"])

    def test_end_marks_a_session_ended(self):
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.main)}):
            agent = load("agent")
            agent.c.append_registry({"session_id": "s1", "name": "eng-a", "role": "engineer",
                                     "started_at": agent.c.now()})
            with mock.patch.object(agent, "pane_for", return_value=None):
                agent.cmd_end(__import__("argparse").Namespace(name="eng-a"))
            self.assertTrue(agent.c.latest_by_name("eng-a")["ended_at"])
            self.assertEqual(agent.active_names(), [])


class Checkpoint(Repo):
    def test_a_pane_showing_a_prompt_gets_the_checkpoint_in_its_inbox(self):
        prompt = (FIXTURES / "prompt-bash.txt").read_text()
        idle = "─" * 20 + "\n❯ \n" + "─" * 20 + "\n"
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.main)}):
            agent = load("agent")
            calls = []

            def fake(*args, check=False):
                calls.append(args)
                if args[0] == "capture-pane":
                    pane = args[args.index("-t") + 1]
                    return subprocess.CompletedProcess(args, 0, prompt if pane == "%1" else idle, "")
                return subprocess.CompletedProcess(args, 0, "", "")
            panes = [{"id": "%1", "name": "lead", "dead": False}, {"id": "%2", "name": "eng-a", "dead": False},
                     {"id": "%3", "name": "needs-me", "dead": False}]
            with mock.patch.object(agent, "tmux", side_effect=fake), \
                    mock.patch.object(agent, "session_exists", return_value=True), \
                    mock.patch.object(agent, "panes", return_value=panes), \
                    mock.patch.object(agent, "check_session_repo"), \
                    mock.patch("sys.stdout"):
                agent.cmd_down(mock.Mock(checkpoint=True))
            typed = [a[a.index("-t") + 1] for a in calls if a[0] == "send-keys"]
            self.assertNotIn("%1", typed)
            self.assertNotIn("%3", typed)
            self.assertIn("%2", typed)
            self.assertTrue(agent.c.inbox_take("lead"))


class SecretScan(Repo):
    def test_key_patterns_are_found_without_any_env_file(self):
        folder = self.main / "agentops" / "conversations"
        folder.mkdir(parents=True)
        (folder / "a.md").write_text("here it is: AKIA" + "ABCDEFGHIJKLMNOP" + " ok\n")
        r = subprocess.run([sys.executable, str(BIN / "secret-scan"), str(folder)], capture_output=True,
                           text=True, cwd=self.main, env=self.env)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("AWS access key", r.stdout)
        self.assertNotIn("ABCDEFGHIJKLMNOP", r.stdout)

    def test_values_from_every_env_file_count(self):
        (self.main / ".env.local").write_text("TOKEN=supersecretvalue123\n")
        (self.main / "notes.txt").write_text("leaked supersecretvalue123\n")
        r = subprocess.run([sys.executable, str(BIN / "secret-scan"), str(self.main / "notes.txt")],
                           capture_output=True, text=True, cwd=self.main, env=self.env)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn(".env.local:TOKEN", r.stdout)


class ReadGuard(Repo):
    def decision(self, tool, tool_input):
        env = {**self.env, "AGENT_NAME": "eng-a", "AGENT_ROLE": "engineer"}
        payload = json.dumps({"tool_name": tool, "tool_input": tool_input, "cwd": str(self.main)})
        r = subprocess.run([sys.executable, str(HOOKS / "guard_ownership.py")], input=payload,
                           capture_output=True, text=True, env=env, check=True)
        return json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"] if r.stdout else "allow"

    def test_secret_reads_are_refused(self):
        for path in (".env", ".env.local", "config/.env.production", "~/.agent-factory/human-token"):
            self.assertEqual(self.decision("Read", {"file_path": str(self.main / path) if "~" not in path else path}),
                             "deny", path)
        self.assertEqual(self.decision("Read", {"file_path": str(self.main / ".env.example")}), "allow")
        self.assertEqual(self.decision("Read", {"file_path": str(self.main / "agentops" / "config")}), "allow")

    def test_agent_factory_itself_is_not_edited(self):
        self.assertEqual(self.decision("Edit", {"file_path": os.path.expanduser(
            "~/.agent-factory/current/hooks/guard_bash.py")}), "deny")


class Identity(Repo):
    def test_an_empty_agent_name_in_an_agent_pane_is_that_agent(self):
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.main), "TMUX_PANE": "%7"}):
            os.environ.pop("AGENT_NAME", None)
            msg = load("msg")
            msg.c._PANE_AGENT.clear()
            with mock.patch.object(msg.c, "_pane_name", return_value="eng-x"):
                self.assertEqual(msg.c.identity()["name"], "eng-x")
                self.assertIn("eng-x's tmux pane", msg.c.agent_caller())
                self.assertIn("agent session", msg.c.human_proof())
            msg.c._PANE_AGENT.clear()


if __name__ == "__main__":
    unittest.main()
