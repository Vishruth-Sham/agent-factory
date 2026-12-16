"""Codex sessions: runtime choice, launch, guards on apply_patch and the Codex gates, the banner,
the per-turn conversation log, messages between sessions, transcripts and the install."""
import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from support import FACTORY, ROOT

BIN = ROOT / "agentops" / "bin"
HOOKS = ROOT / ".claude" / "hooks"
LIB = ROOT / "agentops" / "lib"
sys.path.insert(0, str(LIB))
import agentops_common as common  # noqa: E402

try:
    import tomllib
except ImportError:  # Python 3.10
    tomllib = None


def load(name):
    loader = SourceFileLoader(f"bin_{name}_codex", str(BIN / name))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


def patch(*files, kind="Add"):
    body = "".join(f"*** {kind} File: {f}\n+x\n" for f in files)
    return f"*** Begin Patch\n{body}*** End Patch\n"


class Project(unittest.TestCase):
    """A fresh main checkout per test (git, installed roles and config), sessions keyed by name."""

    def setUp(self):
        self.main = Path(tempfile.mkdtemp())
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.main)], check=True)
        (self.main / "agentops").mkdir()
        for f in ("roles.tsv", "config"):
            shutil.copy(ROOT / "agentops" / f, self.main / "agentops" / f)
        (self.main / "agentops" / "config").write_text(
            (ROOT / "agentops" / "config").read_text().replace("protected =\n", "protected = vendor/*\n", 1))
        self.base = {k: v for k, v in os.environ.items() if not k.startswith("AGENT") and k != "TMUX_PANE"}
        self.base.update(AGENTOPS_MAIN=str(self.main), AGENTOPS_TMUX_SESSION="no-such-tmux-session-for-tests")
        self.addCleanup(shutil.rmtree, self.main, ignore_errors=True)

    def env(self, name="", role="", runtime="codex", lead=""):
        return {**self.base, "AGENT_NAME": name, "AGENT_ROLE": role, "AGENT_RUNTIME": runtime, "AGENT_LEAD": lead}

    def hook(self, script, *args, payload, who=("eng-3", "engineer"), runtime="codex", lead=""):
        r = subprocess.run([sys.executable, str(HOOKS / script), *args], input=json.dumps(payload),
                           capture_output=True, text=True, env=self.env(*who, runtime=runtime, lead=lead))
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout) if r.stdout.strip() else {}

    def event(self, event, name="eng-3", role="engineer", runtime="codex", **payload):
        payload = {"session_id": f"{name}-sid-0000", "cwd": str(self.main), "transcript_path": "", **payload}
        out = self.hook("session_events.py", event, payload=payload, who=(name, role), runtime=runtime)
        return (out.get("hookSpecificOutput") or {}).get("additionalContext", "")

    def run_bin(self, name, *args, who=("", ""), runtime="claude", stdin="", ok=True):
        r = subprocess.run([sys.executable, str(BIN / name), *args], input=stdin, capture_output=True,
                           text=True, env=self.env(*who, runtime=runtime))
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r


# --------------------------------------------------------------------------- roles and patches

class Runtimes(unittest.TestCase):
    def roles(self, text):
        d = Path(tempfile.mkdtemp())
        (d / "agentops").mkdir()
        (d / "agentops" / "roles.tsv").write_text(text)
        with mock.patch.object(common, "main_root", return_value=d):
            return common.roles()

    def test_roles_file_sets_the_runtime_and_an_old_window_column_means_claude(self):
        roles = self.roles("lead opus medium no claude x\neng opus high yes codex y\nqa opus low no command z\n"
                           "ops opus low yes\n")
        self.assertEqual({r: v["runtime"] for r, v in roles.items()},
                         {"lead": "claude", "eng": "codex", "qa": "claude", "ops": "claude"})

    def test_every_installed_role_names_a_known_runtime(self):
        rows = [l.split() for l in (ROOT / "agentops" / "roles.tsv").read_text().splitlines()
                if l.strip() and not l.startswith("#")]
        for row in rows:
            self.assertIn(row[4], common.RUNTIMES, row[0])

    def test_patch_paths_cover_add_update_delete_and_move(self):
        text = ("*** Begin Patch\n*** Add File: a.py\n+1\n*** Update File: b.py\n*** Move to: c.py\n@@\n-x\n+y\n"
                "*** Delete File: d.py\n*** Update File: a.py\n*** End Patch\n")
        self.assertEqual(common.patch_paths(text), ["a.py", "b.py", "c.py", "d.py"])
        self.assertEqual(common.edited_paths("apply_patch", {"command": text})[:1], ["a.py"])
        self.assertEqual(common.edited_paths("Write", {"file_path": "/x/y.md"}), ["/x/y.md"])
        self.assertEqual(common.edited_paths("Bash", {"command": "ls"}), [])


# --------------------------------------------------------------------------- guards

class EditGuard(Project):
    def decision(self, text):
        out = self.hook("guard_ownership.py", payload={
            "tool_name": "apply_patch", "tool_input": {"command": text}, "cwd": str(self.main),
            "session_id": "eng-3-sid-0000", "tool_use_id": "t1"})
        return (out.get("hookSpecificOutput") or {}).get("permissionDecision", "allow")

    def test_a_patch_is_refused_when_any_file_in_it_is(self):
        self.assertEqual(self.decision(patch("src/app.py", "tests/test_app.py")), "allow")
        for bad in ("agentops/tickets/AF-001-x.md", "vendor/lib.js", ".env", "config/.env.local"):
            self.assertEqual(self.decision(patch("src/ok.py", bad)), "deny", bad)
        self.assertEqual(self.decision(patch("vendor/lib.js", kind="Delete")), "deny")

    def test_a_refusal_lands_in_the_turn_log(self):
        self.event("UserPromptSubmit", prompt="go")
        self.decision(patch("agentops/tickets/AF-001-x.md"))
        events = [e for e in map(json.loads, (self.main / "agentops/state/eng-3-sid-0000.turn.jsonl")
                                 .read_text().splitlines()) if e.get("refused")]
        self.assertEqual(events[0]["id"], "t1")


class ShellGuardOnCodex(Project):
    def decision(self, command, runtime="codex"):
        out = self.hook("guard_bash.py", runtime=runtime, payload={
            "tool_name": "Bash", "tool_input": {"command": command}, "cwd": str(self.main),
            "session_id": "eng-3-sid-0000", "tool_use_id": "t1"})
        return (out.get("hookSpecificOutput") or {}).get("permissionDecision", "allow")

    def test_the_same_refusals_as_claude(self):
        for command in ("git add -A", "cat .env", "printenv", "git push --force origin main"):
            self.assertEqual(self.decision(command), "deny", command)

    def test_gates_spelled_for_the_rules_file_run_into_codexs_own_prompt(self):
        # Codex hooks cannot ask: allowed here, and .codex/rules makes Codex ask the human.
        for command in ("agentops/bin/land AF-1", "./agentops/bin/land AF-1",
                        'agentops/bin/ticket close AF-1 --sha abc --verify "scripts/verify -- pytest"'):
            self.assertEqual(self.decision(command), "allow", command)
            self.assertEqual(self.decision(command, runtime="claude"), "ask", command)

    def test_any_other_spelling_of_a_gate_is_refused_on_codex(self):
        for command in ("agentops/bin/ticket move AF-1 done --sha abc", "git status && agentops/bin/land AF-1",
                        "python3 agentops/bin/land AF-1", "timeout 60 agentops/bin/land AF-1",
                        "agentops/bin/land AF-1 > out.txt", "X=1 agentops/bin/land AF-1",
                        "agentops/bin/land $KEY", "/abs/path/agentops/bin/land AF-1"):
            self.assertEqual(self.decision(command), "deny", command)
        out = self.hook("guard_bash.py", payload={"tool_name": "Bash", "cwd": str(self.main),
                                                  "tool_input": {"command": "agentops/bin/ticket move AF-1 done"}})
        self.assertIn("ticket close", out["hookSpecificOutput"]["permissionDecisionReason"])

    def test_a_crashed_guard_refuses_on_codex(self):
        r = subprocess.run([sys.executable, str(HOOKS / "guard_bash.py")], input="not json",
                           capture_output=True, text=True, env=self.env("eng-3", "engineer"))
        self.assertEqual(json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"], "deny")


class HandoffCheck(Project):
    def test_a_patched_handoff_without_counts_is_sent_back(self):
        rel = "agentops/handoffs/eng-3/AF-001.md"
        (self.main / rel).parent.mkdir(parents=True)
        (self.main / rel).write_text("TICKET: AF-001\nCOMMIT: abc\n")
        out = self.hook("post_tool.py", "check_handoff", payload={
            "tool_name": "apply_patch", "tool_input": {"command": patch(rel)}, "cwd": str(self.main)})
        self.assertEqual(out.get("decision"), "block")
        self.assertIn("RESULT", out["reason"])


# --------------------------------------------------------------------------- session events

class CodexSession(Project):
    def test_banner_says_codex_and_how_to_message(self):
        banner = self.event("SessionStart", source="startup")
        self.assertIn("on Codex", banner)
        self.assertIn("agentops/bin/msg", banner)
        tsv = (self.main / "agentops" / "sessions.tsv").read_text().splitlines()
        header, last = tsv[0].split("\t"), tsv[-1].split("\t")
        self.assertEqual(dict(zip(header, last))["runtime"], "codex")

    def test_a_claude_session_is_told_who_runs_on_codex(self):
        self.event("SessionStart", source="startup")
        banner = self.event("SessionStart", name="lead", role="lead", runtime="claude", source="startup")
        self.assertIn("only way to reach a Codex session (on Codex now: eng-3)", banner)
        self.assertIn("SendMessage", banner)

    def test_engineer_sends_handoffs_with_msg(self):
        banner = self.event("SessionStart", source="startup")
        self.assertIn("Your lead: none recorded", banner)
        out = self.hook("session_events.py", "SessionStart", who=("eng-4", "engineer"), lead="lead-web",
                        payload={"session_id": "eng-4-sid", "cwd": str(self.main), "source": "startup"})
        self.assertIn('lead-web (`agentops/bin/msg <name> "…"`)', out["hookSpecificOutput"]["additionalContext"])

    def test_a_turn_is_logged_from_what_the_hooks_saw(self):
        self.event("SessionStart", source="startup")
        self.event("UserPromptSubmit", prompt="[agentops message from lead-web] fix the cart\nplease")
        self.event("PreToolUse", tool_name="apply_patch", tool_use_id="p1",
                   tool_input={"command": patch("src/cart.py")})
        self.event("PreToolUse", tool_name="Bash", tool_use_id="b1",
                   tool_input={"command": "git commit -m 'cart'"})
        self.event("PreToolUse", tool_name="Bash", tool_use_id="b2", tool_input={"command": "git add -A"})
        self.hook("guard_bash.py", payload={"tool_name": "Bash", "tool_input": {"command": "git add -A"},
                                            "cwd": str(self.main), "session_id": "eng-3-sid-0000",
                                            "tool_use_id": "b2"})
        self.event("PreToolUse", tool_name="Bash", tool_use_id="b3", tool_input={"command": "ls"})
        self.event("Stop", last_assistant_message="Fixed the cart.")
        log = next((self.main / "agentops" / "conversations" / "eng-3").glob("*.md")).read_text()
        self.assertIn("message from lead-web → eng-3", log)
        self.assertIn("> fix the cart\n> please", log)
        self.assertIn("changed: src/cart.py", log)
        self.assertIn("commit: `git commit -m 'cart'`", log)
        self.assertIn("✗ refused: Bash git add -A — Stage by path", log)
        self.assertNotIn("ls", log.split("**What it did:**")[1].split("**Answer:**")[0])
        self.assertIn("Fixed the cart.", log)
        self.assertFalse((self.main / "agentops/state/eng-3-sid-0000.turn.jsonl").exists())

    def test_an_interrupted_turn_is_logged_and_leaves_the_session_idle(self):
        self.event("UserPromptSubmit", prompt="land it")
        self.event("PermissionRequest", tool_name="Bash", tool_use_id="b1",
                   tool_input={"command": "agentops/bin/land AF-1", "description": "land merges"})
        self.assertEqual(common_state(self.main, "eng-3-sid-0000")["state"], "waiting for you")
        self.event("Interrupt")
        self.assertEqual(common_state(self.main, "eng-3-sid-0000")["state"], "idle")
        log = next((self.main / "agentops" / "conversations" / "eng-3").glob("*.md")).read_text()
        self.assertIn("interrupted", log)

    def test_an_answered_prompt_goes_back_to_working(self):
        self.event("UserPromptSubmit", prompt="land it")
        self.event("PermissionRequest", tool_name="Bash", tool_use_id="b1", tool_input={"command": "x"})
        self.event("PostToolUse", tool_name="Bash", tool_use_id="b1", tool_input={"command": "x"},
                   tool_response="ok")
        self.assertEqual(common_state(self.main, "eng-3-sid-0000")["state"], "working")


def common_state(main: Path, sid: str) -> dict:
    return json.loads((main / "agentops" / "state" / f"{sid}.json").read_text())


# --------------------------------------------------------------------------- messages

class Messages(Project):
    def test_a_message_waits_in_the_inbox_and_arrives_at_the_next_turn_once(self):
        self.event("SessionStart", source="startup")
        r = self.run_bin("msg", "eng-3", "--file", "-", stdin="AF-2 is yours\nstart with the API",
                         who=("lead-web", "lead"))
        self.assertIn("queued for eng-3", r.stdout)
        seen = self.event("UserPromptSubmit", prompt="hello")
        self.assertIn("[agentops message from lead-web] AF-2 is yours\nstart with the API", seen)
        self.assertNotIn("AF-2 is yours", self.event("UserPromptSubmit", prompt="again"))
        log = (self.main / "agentops" / "worklog" / "lead-web.md").read_text()
        self.assertIn("lead-web → eng-3 · queued", log)

    def test_claude_sessions_get_their_inbox_too(self):
        self.event("SessionStart", name="lead", role="lead", runtime="claude", source="startup")
        self.run_bin("msg", "lead", "HANDOFF AF-2", who=("eng-3", "engineer"), runtime="codex")
        self.assertIn("[agentops message from eng-3] HANDOFF AF-2",
                      self.event("UserPromptSubmit", name="lead", role="lead", runtime="claude", prompt="x"))

    def test_unknown_recipients_and_empty_messages_are_refused(self):
        self.assertIn("no session named", self.run_bin("msg", "eng-9", "hi", ok=False).stderr)
        self.event("SessionStart", source="startup")
        self.assertNotEqual(self.run_bin("msg", "eng-3", "  ", ok=False).returncode, 0)

    def test_a_message_never_answers_an_approval_prompt(self):
        msg = load("msg")
        with mock.patch.object(msg, "waiting_on_human", return_value=True), \
             mock.patch.object(msg, "live_pane", return_value="%1") as pane, \
             mock.patch.object(msg, "type_into") as typed, \
             mock.patch.object(msg.c, "latest_by_name", return_value={"name": "eng-3"}), \
             mock.patch.object(msg, "known", return_value={"eng-3": {}}), \
             mock.patch.object(msg.c, "inbox_put") as queued, mock.patch.object(msg.c, "log_message"), \
             mock.patch.object(sys, "argv", ["msg", "eng-3", "hi"]), \
             contextlib.redirect_stdout(io.StringIO()):
            msg.main()
        typed.assert_not_called()
        queued.assert_called_once()
        self.assertTrue(pane.call_count <= 1)

    def test_the_sender_header_round_trips(self):
        text = common.message_text("lead-web", "go", "AF-7")
        m = common.MESSAGE_HEAD.match(text)
        self.assertEqual((m.group(1), m.group(2), text[m.end():]), ("lead-web", "AF-7", "go"))


# --------------------------------------------------------------------------- launcher

class Launcher(Project):
    def setUp(self):
        super().setUp()
        (self.main / ".claude" / "agents").mkdir(parents=True)
        (self.main / ".claude" / "agents" / "engineer.md").write_text(
            "---\nname: engineer\nmodel: opus\n---\nYou are an **engineer**. Say \"done\" — ✓ 🚀\n")
        (self.main / "CLAUDE.agent-factory.md").write_text("# Rules\nStage by path.\n")
        shutil.copy(ROOT / "agentops" / "codex.md", self.main / "agentops" / "codex.md")
        self.agent = load("agent")
        self.patches = [mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.main)})]
        for p in self.patches:
            p.start()
            self.addCleanup(p.stop)

    def script(self, cwd, resume=None, model="opus"):
        cmd = self.agent.launch_command("eng-3", "engineer", cwd, "AF-1", model, "high", resume, "go", "lead-web",
                                        "codex")
        self.assertTrue(cmd.startswith("exec sh "))
        return (self.main / "agentops" / "state" / "launch-eng-3.sh").read_text()

    def test_a_worktree_session_gets_the_main_checkout_its_model_effort_sandbox_and_hooks(self):
        wt = self.main / ".worktrees" / "eng-3"
        wt.mkdir(parents=True)
        text = self.script(wt)
        self.assertIn(f"cd {wt}", text)
        for line in ("export AGENT_RUNTIME=codex", "export AGENT_NAME=eng-3", "export AGENT_LEAD=lead-web"):
            self.assertIn(line, text)
        exec_line = text.splitlines()[-1]
        self.assertIn(f"-C {wt}", exec_line)
        self.assertIn(f"--add-dir {self.main}", exec_line)
        self.assertIn("""-c 'model_reasoning_effort="high"'""", exec_line)
        self.assertIn("-s workspace-write -a on-request", exec_line)
        self.assertIn("sandbox_workspace_write.network_access=true", exec_line)
        self.assertIn("--dangerously-bypass-hook-trust", exec_line)
        self.assertNotIn(" -m ", exec_line)  # opus is a Claude model; codex_model is empty
        self.assertTrue(exec_line.endswith(" go"))

    def test_resume_reopens_the_thread_without_add_dir(self):
        wt = self.main / ".worktrees" / "eng-3"
        wt.mkdir(parents=True)
        exec_line = self.script(wt, resume="01a2-sid").splitlines()[-1]
        self.assertIn("codex resume 01a2-sid", exec_line)
        self.assertNotIn("--add-dir", exec_line)

    def test_models(self):
        self.assertEqual(self.agent.codex_model("gpt-6.3"), "gpt-6.3")
        for claude in ("opus", "sonnet", "haiku", "claude-opus-5-5", "codex", ""):
            self.assertEqual(self.agent.codex_model(claude), "", claude)
        cfg = self.main / "agentops" / "config"
        cfg.write_text(cfg.read_text().replace("codex_model =\n", "codex_model = gpt-6.3-astra\n"))
        self.assertEqual(self.agent.codex_model("opus"), "gpt-6.3-astra")
        self.assertIn(" -m gpt-6.3-astra ", self.script(self.main).splitlines()[-1])

    def test_config_switches(self):
        cfg = self.main / "agentops" / "config"
        cfg.write_text(cfg.read_text().replace("codex_hook_trust = bypass", "codex_hook_trust = review")
                       .replace("codex_network = yes", "codex_network = no"))
        exec_line = self.script(self.main).splitlines()[-1]
        self.assertNotIn("--dangerously-bypass-hook-trust", exec_line)
        self.assertIn("network_access=false", exec_line)
        self.assertNotIn("--add-dir", exec_line)  # the main checkout is its own folder

    @unittest.skipIf(tomllib is None, "tomllib needs Python 3.11")
    def test_instructions_are_a_toml_string_holding_rules_role_and_mapping(self):
        import shlex
        words = shlex.split(self.script(self.main).splitlines()[-1])
        value = next(w for w in words if w.startswith("developer_instructions="))
        parsed = tomllib.loads(value)["developer_instructions"]
        self.assertEqual(parsed, self.agent.codex_instructions("engineer"))
        self.assertIn("agent-factory on Codex", parsed)
        self.assertIn("Stage by path.", parsed)
        self.assertIn('You are an **engineer**. Say "done" — ✓ 🚀', parsed)
        self.assertNotIn("model: opus", parsed)

    def test_runtime_choice(self):
        self.assertEqual(self.agent.runtime_for(None, {"runtime": "codex"}), "codex")
        self.assertEqual(self.agent.runtime_for("claude", {"runtime": "codex"}), "claude")
        self.assertEqual(self.agent.runtime_for(None, {"runtime": "claude"}, {"runtime": "codex"}), "codex")
        self.assertEqual(self.agent.runtime_for(None, {"runtime": "codex"}, {"runtime": ""}), "codex")

    def test_claude_launch_is_unchanged(self):
        cmd = self.agent.launch_command("eng-3", "engineer", self.main, "", "opus", "high", None, None, "")
        self.assertIn("AGENT_RUNTIME=claude", cmd)
        self.assertIn("--agent engineer --model opus --effort high", cmd)


# --------------------------------------------------------------------------- tickets, dashboard, transcripts

class TicketClose(Project):
    def test_close_is_move_to_done_with_the_same_checks(self):
        key = self.run_bin("ticket", "new", "--title", "x").stdout.split()[0]
        r = self.run_bin("ticket", "close", key, ok=False)
        self.assertIn("not an allowed transition", r.stderr)
        self.assertIn("done", r.stderr)


class Dashboard(unittest.TestCase):
    def test_the_model_of_the_latest_codex_turn(self):
        status = load("status")
        f = Path(tempfile.mkdtemp()) / "rollout.jsonl"
        f.write_text("\n".join(json.dumps(x) for x in [
            {"type": "session_meta", "payload": {"id": "s"}},
            {"type": "turn_context", "payload": {"model": "gpt-6.2"}},
            {"type": "turn_context", "payload": {"model": "gpt-6.3-astra"}},
            {"type": "response_item", "payload": {"type": "message"}}]) + "\n")
        self.assertEqual(status.live_model(str(f)), "gpt-6.3-astra")


class Transcripts(Project):
    def test_codex_rollouts_of_this_project_are_found_and_backed_up(self):
        home = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, home, ignore_errors=True)
        day = home / "sessions" / "2026" / "12" / "16"
        day.mkdir(parents=True)
        for sid, cwd in (("01a2-ours", self.main / ".worktrees" / "eng-3"), ("01a2-other", Path("/elsewhere"))):
            (day / f"rollout-2026-12-16T10-00-00-{sid}.jsonl").write_text(json.dumps(
                {"type": "session_meta", "payload": {"id": sid, "cwd": str(cwd), "timestamp": "2026-12-16T10:00:00Z"}})
                + "\n")
        env = {**self.env(), "CODEX_HOME": str(home), "CLAUDE_PROJECTS_DIR": str(home / "none"), "HOME": str(home)}
        self.event("SessionStart", source="startup", cwd=str(self.main / ".worktrees" / "eng-3"))
        r = subprocess.run([sys.executable, str(BIN / "transcripts"), "backup"], capture_output=True, text=True,
                           env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("backup: 1 transcripts", r.stdout)
        self.assertTrue((self.main / "claude-code-transcripts" / "codex-sessions" /
                         "rollout-2026-12-16T10-00-00-01a2-ours.jsonl").exists())


# --------------------------------------------------------------------------- install

class Installed(unittest.TestCase):
    def test_codex_hooks_run_the_same_scripts_through_the_main_checkout(self):
        hooks = json.loads((ROOT / ".codex" / "hooks.json").read_text())["hooks"]
        self.assertEqual(set(hooks), {"SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
                                      "PostToolUse", "Stop", "Interrupt", "SessionEnd"})
        for event, groups in hooks.items():
            for group in groups:
                for h in group["hooks"]:
                    self.assertTrue(h["command"].startswith("AGENT_RUNTIME=codex "), h["command"])
                    script = h["command"].split("/.claude/hooks/run\" ")[1].split()[0]
                    self.assertTrue((HOOKS / script).exists(), script)
        matchers = {g.get("matcher") for g in hooks["PreToolUse"]}
        self.assertIn("^Bash$", matchers)
        self.assertIn("^(apply_patch|Edit|Write)$", matchers)

    def test_skills_rules_and_agents_md(self):
        skills = ROOT / ".agents" / "skills"
        self.assertTrue(skills.is_symlink())
        self.assertTrue((skills / "team" / "SKILL.md").exists())
        self.assertIn("agent-factory", (ROOT / "AGENTS.md").read_text())
        self.assertTrue((ROOT / ".codex" / "rules" / "agent-factory.rules").exists())

    @unittest.skipUnless(shutil.which("codex"), "codex not installed")
    def test_the_rules_file_asks_exactly_for_the_gates(self):
        rules = str(ROOT / ".codex" / "rules" / "agent-factory.rules")
        for command, want in (("agentops/bin/land AF-1", "prompt"), ("./agentops/bin/land AF-1 --dry-run", "prompt"),
                              ("agentops/bin/ticket close AF-1 --sha x", "prompt"),
                              ("agentops/bin/ticket move AF-1 in-review", None),
                              ("agentops/bin/ticket show AF-1", None)):
            r = subprocess.run(["codex", "execpolicy", "check", "--rules", rules, "--", *command.split()],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(json.loads(r.stdout).get("decision"), want, command)

    def test_merge_keeps_your_codex_hooks_agents_md_and_skills_and_upgrade_does_not_duplicate(self):
        repo = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, repo, ignore_errors=True)
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        (repo / ".codex").mkdir()
        mine = {"matcher": "Bash", "hooks": [{"type": "command", "command": "my-hook"}]}
        (repo / ".codex" / "hooks.json").write_text(json.dumps({"hooks": {"PreToolUse": [mine]}}))
        (repo / "AGENTS.md").write_text("# My project\n\nUse tabs.\n")
        (repo / ".agents" / "skills" / "mine").mkdir(parents=True)
        install = [sys.executable, str(FACTORY / "install.py"), str(repo)]
        subprocess.run(install, check=True, capture_output=True)
        stale = json.loads((repo / ".codex" / "hooks.json").read_text())
        stale["hooks"]["Stop"][0]["hooks"][0]["command"] += " --old"  # what an older version wrote
        (repo / ".codex" / "hooks.json").write_text(json.dumps(stale))
        subprocess.run(install + ["--upgrade"], check=True, capture_output=True)
        subprocess.run(install + ["--upgrade"], check=True, capture_output=True)
        hooks = json.loads((repo / ".codex" / "hooks.json").read_text())["hooks"]
        self.assertIn(mine, hooks["PreToolUse"])
        self.assertEqual(len(hooks["PreToolUse"]), 4)
        self.assertEqual(len(hooks["Stop"]), 1)
        self.assertNotIn("--old", json.dumps(hooks))
        agents = (repo / "AGENTS.md").read_text()
        self.assertTrue(agents.startswith("# My project\n\nUse tabs.\n"))
        self.assertEqual(agents.count("## agent-factory"), 1)
        self.assertTrue((repo / ".agents" / "skills" / "mine").is_dir())
        self.assertTrue((repo / ".agents" / "skills" / "team").is_symlink())
        self.assertTrue((repo / ".agents" / "skills" / "team" / "SKILL.md").exists())


if __name__ == "__main__":
    unittest.main()
