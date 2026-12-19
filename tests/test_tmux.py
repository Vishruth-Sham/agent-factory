"""The team's tmux windows: found by name in any tmux version's output, and kept when their program exits."""
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from support import ROOT

BIN = ROOT / "agentops" / "bin"


def load(name, tag):
    loader = SourceFileLoader(f"bin_{name}_{tag}", str(BIN / name))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


class Formats(unittest.TestCase):
    """tmux 3.8 prints a tab inside a -F format as `_`: no format may rely on one."""

    def listed(self, module, call, output):
        seen = []

        def fake(*args, **kw):
            seen.append(args)
            return subprocess.CompletedProcess(args, 0, output, "")
        with mock.patch.object(module, "tmux", side_effect=fake):
            result = call()
        fmt = next(a[a.index("-F") + 1] for a in seen if "-F" in a)
        self.assertNotIn("\t", fmt)
        return result

    def test_agent_finds_panes_by_name(self):
        agent = load("agent", "fmt")
        out = "%1|0|dashboard|dashboard\n%7|1|eng-3|eng-3\n"
        panes = self.listed(agent, agent.panes, out)
        self.assertEqual(panes[1], {"id": "%7", "window": "eng-3", "name": "eng-3", "dead": True})
        with mock.patch.object(agent, "panes", return_value=panes):
            self.assertEqual(agent.pane_for("eng-3")["id"], "%7")

    def test_msg_finds_a_live_pane(self):
        msg = load("msg", "fmt")
        self.assertEqual(self.listed(msg, lambda: msg.live_pane("eng-3"), "%1|0|lead\n%2|0|eng-3\n"), "%2")
        self.assertEqual(self.listed(msg, lambda: msg.live_pane("eng-3"), "%2|1|eng-3\n"), "")

    def test_fields_split_back(self):
        sys.path.insert(0, str(ROOT / "agentops" / "lib"))
        import agentops_common as c
        self.assertEqual(c.tmux_format("pane_id", "@name"), "#{pane_id}|#{@name}")
        self.assertEqual(c.tmux_fields("%1|0", 3), ["%1", "0", ""])


@unittest.skipUnless(shutil.which("tmux"), "tmux not installed")
class RealTmux(unittest.TestCase):
    """Against a private tmux server: a window whose program exits stays, dead, findable by name."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="af-tmux-"))
        main = self.tmp / "repo"
        subprocess.run(["git", "init", "-q", str(main)], check=True)
        (main / "agentops").mkdir()
        shutil.copy(ROOT / "agentops" / "config", main / "agentops" / "config")
        env = {"TMUX_TMPDIR": str(self.tmp), "AGENTOPS_MAIN": str(main), "AGENTOPS_TMUX_SESSION": "af-test"}
        patcher = mock.patch.dict(os.environ, env)
        patcher.start()
        os.environ.pop("TMUX", None)
        os.environ.pop("TMUX_PANE", None)
        self.addCleanup(patcher.stop)
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.addCleanup(subprocess.run, ["tmux", "kill-server"], capture_output=True)
        self.agent = load("agent", "real")
        self.main = main
        # This throwaway repo has no dashboard script; a long-lived stand-in keeps the session up.
        dash = mock.patch.object(self.agent, "dashboard_cmd", return_value="sleep 60")
        dash.start()
        self.addCleanup(dash.stop)

    def test_a_crashed_session_keeps_its_window_and_is_found_by_name(self):
        pid = self.agent.new_pane("eng-3", self.main, "sleep 1; exit 3")
        self.assertTrue(pid.startswith("%"))
        self.assertEqual(self.agent.pane_for("eng-3")["id"], pid)
        for _ in range(50):
            pane = self.agent.pane_for("eng-3")
            if pane and pane["dead"]:
                break
            time.sleep(0.1)
        self.assertIsNotNone(pane, "the window vanished when its program exited")
        self.assertTrue(pane["dead"])
        self.assertEqual(pane["window"], "eng-3")

    def test_another_repos_session_is_never_reached(self):
        # tmux prefix-matches a bare `-t af-test`; a repo whose session isn't running must not
        # see, message or open windows in another repo's `af-test-shop` team.
        subprocess.run(["tmux", "new-session", "-d", "-s", "af-test-shop", "-n", "eng-x", "sleep 60"], check=True)
        subprocess.run(["tmux", "set", "-p", "-t", "=af-test-shop:", "@name", "eng-x"], check=True)
        self.assertFalse(self.agent.session_exists())
        self.assertEqual(self.agent.panes(), [])
        msg = load("msg", "iso")
        self.assertEqual(msg.live_pane("eng-x"), "")
        self.agent.new_pane("eng-3", self.main, "sleep 60")
        other = subprocess.run(["tmux", "list-windows", "-t", "=af-test-shop:", "-F", "#{window_name}"],
                               capture_output=True, text=True).stdout.split()
        self.assertEqual(other, ["eng-x"])
        self.assertTrue(self.agent.session_exists())
        self.assertIn("eng-3", [p["name"] for p in self.agent.panes()])


if __name__ == "__main__":
    unittest.main()
