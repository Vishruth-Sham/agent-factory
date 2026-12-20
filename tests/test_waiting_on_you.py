"""a guard's ask shows the session as waiting on the human, until that call runs or the turn ends."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from support import BIN, HARNESS, HOOKS, LIB, ROOT



class WaitingOnYou(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.root)], check=True)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("AGENT") and k != "TMUX_PANE"}
        self.env["AGENTOPS_MAIN"] = str(self.root)
        (self.root / "agentops").mkdir()
        (self.root / "agentops" / "config").write_text((ROOT / "agentops" / "config").read_text())

    def hook(self, script, payload, *args):
        subprocess.run([sys.executable, str(HOOKS / script), *args], input=json.dumps(payload),
                       capture_output=True, text=True, env=self.env, check=True)

    def state(self):
        return json.loads((self.root / "agentops" / "state" / "s1.json").read_text())

    def ask(self, tool_use_id="t1"):
        self.hook("guard_bash.py", {"session_id": "s1", "tool_use_id": tool_use_id, "cwd": str(self.root),
                                    "tool_input": {"command": "af ticket move AF-1 done"}})

    def test_an_ask_marks_the_session_waiting(self):
        self.ask()
        self.assertEqual(self.state()["state"], "waiting for you")
        self.assertIn("closes a ticket", self.state()["last_action"])

    def test_the_same_call_does_not_clear_it(self):
        self.ask()
        self.hook("session_events.py", {"session_id": "s1", "tool_use_id": "t1", "tool_name": "Bash",
                                        "tool_input": {"command": "x"}}, "PreToolUse")
        self.assertEqual(self.state()["state"], "waiting for you")

    def test_another_call_does_not_clear_it(self):
        self.ask()
        self.hook("session_events.py", {"session_id": "s1", "tool_use_id": "t2", "tool_name": "Bash",
                                        "tool_input": {"command": "x"}}, "PreToolUse")
        self.assertEqual(self.state()["state"], "waiting for you")

    def test_the_asked_calls_result_clears_it(self):
        self.ask()
        self.hook("session_events.py", {"session_id": "s1", "tool_use_id": "t1", "tool_name": "Bash",
                                        "tool_input": {"command": "x"}}, "PostToolUse")
        self.assertEqual(self.state()["state"], "working")


if __name__ == "__main__":
    unittest.main()
