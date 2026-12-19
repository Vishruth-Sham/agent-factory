"""What the Mac app reads from files: what a waiting session asked for, and which tmux session a
repo's team runs in."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from support import FACTORY, ROOT

HOOKS = ROOT / ".claude" / "hooks"
sys.path.insert(0, str(ROOT / "agentops" / "lib"))
import agentops_common as common  # noqa: E402


class Project(unittest.TestCase):
    def setUp(self):
        self.main = Path(tempfile.mkdtemp())
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.main)], check=True)
        (self.main / "agentops").mkdir()
        shutil.copy(ROOT / "agentops" / "roles.tsv", self.main / "agentops" / "roles.tsv")
        shutil.copy(FACTORY / "template" / "agentops" / "config", self.main / "agentops" / "config")
        self.addCleanup(shutil.rmtree, self.main, ignore_errors=True)
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith("AGENT") and k != "TMUX_PANE"}
        self.env["AGENTOPS_MAIN"] = str(self.main)

    def run_hook(self, script, *args, payload, runtime="claude"):
        env = {**self.env, "AGENT_NAME": "lead-web", "AGENT_ROLE": "lead", "AGENT_RUNTIME": runtime}
        r = subprocess.run([sys.executable, str(HOOKS / script), *args], input=json.dumps(payload),
                           capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def state(self):
        return json.loads((self.main / "agentops" / "state" / "lead-sid.json").read_text())


class AskedCommand(Project):
    def payload(self, command, tool_use_id="t1", **extra):
        return {"session_id": "lead-sid", "cwd": str(self.main), "tool_name": "Bash",
                "tool_use_id": tool_use_id, "tool_input": {"command": command}, **extra}

    def test_the_guards_ask_records_the_command_and_its_ticket(self):
        out = self.run_hook("guard_bash.py", payload=self.payload("agentops/bin/land af-12"))
        self.assertEqual(json.loads(out)["hookSpecificOutput"]["permissionDecision"], "ask")
        st = self.state()
        self.assertEqual((st["state"], st["asked_command"], st["asked_ticket"], st["asked_tool"]),
                         ("waiting for you", "agentops/bin/land af-12", "AF-12", "t1"))

    def test_codex_permission_request_records_it_too(self):
        self.run_hook("session_events.py", "PermissionRequest", runtime="codex",
                      payload=self.payload("agentops/bin/ticket close AF-3 --sha abc", "t2"))
        st = self.state()
        self.assertEqual((st["asked_command"], st["asked_ticket"]),
                         ("agentops/bin/ticket close AF-3 --sha abc", "AF-3"))

    def test_cleared_once_the_session_moves_on(self):
        for event, runtime, extra in (("PreToolUse", "claude", {"tool_use_id": "t9"}),
                                      ("PostToolUse", "codex", {}),
                                      ("Stop", "claude", {"transcript_path": ""}),
                                      ("Interrupt", "codex", {})):
            self.run_hook("guard_bash.py", payload=self.payload("agentops/bin/land AF-12"))
            self.assertEqual(self.state()["asked_ticket"], "AF-12")
            self.run_hook("session_events.py", event, runtime=runtime, payload=self.payload("ls", **extra))
            st = self.state()
            self.assertEqual((st["asked_command"], st["asked_ticket"], st["asked_tool"]), ("", "", ""), event)

    def test_the_asked_call_itself_leaves_it_waiting(self):
        self.run_hook("guard_bash.py", payload=self.payload("agentops/bin/land AF-12"))
        self.run_hook("session_events.py", "PreToolUse", payload=self.payload("agentops/bin/land AF-12"))
        self.assertEqual(self.state()["asked_ticket"], "AF-12")

    def test_no_key_in_the_command(self):
        self.assertEqual(common.asked("agentops/bin/land $KEY", "x")["asked_ticket"], "")


class TmuxSession(Project):
    def session(self, **env):
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.main), **env}, clear=False):
            if "AGENTOPS_TMUX_SESSION" not in env:
                os.environ.pop("AGENTOPS_TMUX_SESSION", None)
            return common.tmux_session()

    def test_config_names_it_and_the_environment_overrides(self):
        self.assertEqual(self.session(), "agents")
        cfg = self.main / "agentops" / "config"
        cfg.write_text(cfg.read_text().replace("tmux_session = agents\n", "tmux_session = agents-shop\n"))
        self.assertEqual(self.session(), "agents-shop")
        self.assertEqual(self.session(AGENTOPS_TMUX_SESSION="other"), "other")

    def test_an_old_config_without_the_key_keeps_agents(self):
        cfg = self.main / "agentops" / "config"
        cfg.write_text("\n".join(l for l in cfg.read_text().splitlines() if not l.startswith("tmux_session")))
        self.assertEqual(self.session(), "agents")

    def test_characters_tmux_reads_as_separators_are_replaced(self):
        self.assertEqual(self.session(AGENTOPS_TMUX_SESSION="my.app:1"), "my-app-1")

    def test_agent_and_msg_use_it(self):
        cfg = self.main / "agentops" / "config"
        cfg.write_text(cfg.read_text().replace("tmux_session = agents\n", "tmux_session = agents-shop\n"))
        for script in ("agent", "msg"):
            code = ("import sys; from importlib.machinery import SourceFileLoader; "
                    f"m = SourceFileLoader('m', {str(ROOT / 'agentops' / 'bin' / script)!r}).load_module(); "
                    "print(m.SESSION)")
            env = {k: v for k, v in self.env.items() if k != "AGENTOPS_TMUX_SESSION"}
            r = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, env=env)
            self.assertEqual(r.stdout.strip(), "agents-shop", script + r.stderr)


class InstallNamesTheSession(unittest.TestCase):
    def install(self, folder, *args):
        repo = Path(tempfile.mkdtemp()) / folder
        self.addCleanup(shutil.rmtree, repo.parent, ignore_errors=True)
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        r = subprocess.run([sys.executable, str(FACTORY / "install.py"), str(repo), *args],
                           capture_output=True, text=True)
        return repo, r

    def value(self, repo):
        line = next(l for l in (repo / "agentops" / "config").read_text().splitlines()
                    if l.startswith("tmux_session"))
        return line.split("=", 1)[1].strip()

    def test_a_new_install_gets_a_session_of_its_own(self):
        repo, _ = self.install("my.shop app")
        self.assertEqual(self.value(repo), "agents-my-shop-app")

    def test_an_explicit_name_and_an_upgrade_that_keeps_it(self):
        repo, _ = self.install("shop", "--tmux-session", "team-shop")
        self.assertEqual(self.value(repo), "team-shop")
        subprocess.run([sys.executable, str(FACTORY / "install.py"), str(repo), "--upgrade"], check=True,
                       capture_output=True)
        self.assertEqual(self.value(repo), "team-shop")

    def test_a_bad_name_is_refused(self):
        _, r = self.install("shop", "--tmux-session", "a:b")
        self.assertNotEqual(r.returncode, 0)


if __name__ == "__main__":
    unittest.main()
