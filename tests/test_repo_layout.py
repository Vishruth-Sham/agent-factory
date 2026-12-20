"""The code lives outside the repo: install.py, `af init`, `af migrate`, and the split sessions registry."""
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from support import BIN, FACTORY, HARNESS, LIB, ROOT

sys.path.insert(0, str(LIB))
import agentops_common as c  # noqa: E402

OLD = "59ba39b"  # the last commit with the in-repo install (template/ + install.py)
GIT_ID = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]


def tmp(test) -> Path:
    path = Path(tempfile.mkdtemp())
    test.addCleanup(shutil.rmtree, path, ignore_errors=True)
    return path


def new_repo(test, name="shop") -> Path:
    repo = tmp(test) / name
    subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
    return repo


def files(root: Path) -> set[str]:
    return {p.relative_to(root).as_posix() for p in root.rglob("*")
            if (p.is_file() or p.is_symlink()) and ".git" not in p.relative_to(root).parts}


class Install(unittest.TestCase):
    def install(self, home):
        return subprocess.run([sys.executable, str(FACTORY / "install.py"), "--home", str(home), "--quiet"],
                              capture_output=True, text=True, check=True).stdout.strip()

    def test_a_version_folder_a_current_link_and_af(self):
        home = tmp(self)
        first = Path(self.install(home))
        self.assertEqual((home / "current").resolve(), first)
        self.assertTrue((first / ".claude-plugin" / "plugin.json").exists())
        self.assertTrue(os.access(first / "bin" / "af", os.X_OK))
        r = subprocess.run([str(home / "bin" / "af"), "version"], capture_output=True, text=True, check=True)
        self.assertIn(str(first), r.stdout)
        self.assertEqual(Path(self.install(home)), first)  # same code: same folder, nothing copied
        self.assertEqual(len(list((home / "versions").iterdir())), 1)

    def test_settings_hooks_point_at_the_home_not_the_repo(self):
        settings = json.loads((HARNESS / "settings.json").read_text())
        commands = [h["command"] for groups in settings["hooks"].values() for g in groups for h in g["hooks"]]
        self.assertIn("SubagentStart", settings["hooks"])
        for command in commands:
            self.assertIn("${AF_HOME:-$HOME/.agent-factory/current}/hooks/", command)
            self.assertNotIn("CLAUDE_PROJECT_DIR", command)
            script = command.split("/hooks/")[1].split('"')[0]
            self.assertTrue((HARNESS / "hooks" / script).exists(), script)

    def test_every_role_and_skill_is_in_the_plugin(self):
        for role in c.roles():
            self.assertTrue((HARNESS / "agents" / f"{role}.md").exists(), role)
        self.assertTrue((HARNESS / "skills" / "team" / "SKILL.md").exists())


class Init(unittest.TestCase):
    def test_writes_settings_and_record_folders_and_no_code(self):
        repo = new_repo(self)
        subprocess.run([sys.executable, str(BIN / "init"), str(repo), "--prefix", "web"], check=True,
                       capture_output=True)
        got = files(repo)
        self.assertIn("agentops/config", got)
        self.assertIn("agentops/ownership.tsv", got)
        self.assertIn("agentops/tickets/.gitkeep", got)
        self.assertFalse([f for f in got if f.startswith((".claude", ".codex", ".agents", "scripts", "agentops/bin",
                                                          "agentops/lib"))], got)
        config = (repo / "agentops" / "config").read_text()
        self.assertIn("ticket_prefix = WEB", config)
        self.assertIn(f"format = {c.FORMAT}", config)
        self.assertRegex(config, r"tmux_session = agents-shop-[0-9a-f]{4}\n")
        ignore = (repo / ".gitignore").read_text().splitlines()
        for line in ("agentops/sessions.local.tsv", "agentops/state/", "agentops/away-minutes"):
            self.assertIn(line, ignore)

    def test_never_overwrites(self):
        repo = new_repo(self)
        (repo / "agentops").mkdir()
        (repo / "agentops" / "roles.tsv").write_text("lead opus high no claude mine\n")
        subprocess.run([sys.executable, str(BIN / "init"), str(repo)], check=True, capture_output=True)
        self.assertEqual((repo / "agentops" / "roles.tsv").read_text(), "lead opus high no claude mine\n")


class SplitRegistry(unittest.TestCase):
    def test_paths_stay_on_this_machine(self):
        repo = new_repo(self)
        (repo / "agentops").mkdir()
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(repo)}):
            c.append_registry({"started_at": "2026-12-20T09:00:00+00:00", "name": "eng-a", "role": "engineer",
                               "session_id": "s-1", "cwd": str(repo / ".worktrees" / "eng-a"),
                               "transcript_path": "/Users/me/.claude/projects/x/s-1.jsonl"})
            c.append_registry({"started_at": "2026-12-20T09:01:00+00:00", "name": "lead", "role": "lead",
                               "session_id": "s-2", "cwd": str(repo), "transcript_path": ""})
            shared = (repo / "agentops" / "sessions.tsv").read_text()
            self.assertNotIn("/Users/me", shared)
            self.assertNotIn(str(repo), shared)
            self.assertIn("\t.worktrees/eng-a\t", shared)
            local = (repo / "agentops" / "sessions.local.tsv").read_text()
            self.assertIn("/Users/me/.claude/projects/x/s-1.jsonl", local)
            rows = c.read_registry()
            self.assertEqual(Path(rows[0]["cwd"]).resolve(), (repo / ".worktrees" / "eng-a").resolve())
            self.assertEqual(rows[0]["transcript_path"], "/Users/me/.claude/projects/x/s-1.jsonl")
            self.assertEqual(rows[1]["cwd"], str(repo))
            # a fresh clone (no local file) still knows who ran where, relative to the repo
            (repo / "agentops" / "sessions.local.tsv").unlink()
            rows = c.read_registry()
            self.assertEqual(Path(rows[0]["cwd"]).resolve(), (repo / ".worktrees" / "eng-a").resolve())
            self.assertEqual(rows[0]["transcript_path"], "")


def have_old_commit() -> bool:
    return subprocess.run(["git", "-C", str(FACTORY), "cat-file", "-e", f"{OLD}^{{commit}}"],
                          capture_output=True).returncode == 0


@unittest.skipUnless(have_old_commit(), f"needs agent-factory's history (commit {OLD})")
class Migrate(unittest.TestCase):
    """An install made by the last in-repo version, edited the way a team would, then migrated."""

    def setUp(self):
        old = tmp(self) / "old"
        old.mkdir()
        archive = subprocess.run(["git", "-C", str(FACTORY), "archive", OLD, "install.py", "template"],
                                 capture_output=True, check=True).stdout
        tarfile.open(fileobj=io.BytesIO(archive)).extractall(old, filter="data")
        self.repo = new_repo(self)
        (self.repo / "CLAUDE.md").write_text("# Shop\n\nUse tabs.\n")
        subprocess.run([sys.executable, str(old / "install.py"), str(self.repo)], check=True, capture_output=True)
        rules = self.repo / "CLAUDE.agent-factory.md"
        rules.write_text(rules.read_text().replace("- **What:** _one paragraph_", "- **What:** a web shop"))
        settings = json.loads((self.repo / ".claude" / "settings.json").read_text())
        settings["hooks"]["Stop"].append({"hooks": [{"type": "command", "command": "my-own-hook"}]})
        (self.repo / ".claude" / "settings.json").write_text(json.dumps(settings))
        edited = self.repo / ".claude" / "skills" / "triage" / "SKILL.md"
        edited.write_text(edited.read_text() + "\nOur own triage step.\n")
        (self.repo / "agentops" / "tickets" / "AF-001-x.md").write_text("key: AF-001\n---\nbody\n")
        (self.repo / "agentops" / "sessions.tsv").write_text(
            "\t".join(c.REGISTRY_FIELDS) + "\n" + "\t".join(
                {"started_at": "2026-12-01T09:00:00+00:00", "name": "lead", "role": "lead", "session_id": "s-9",
                 "cwd": str(self.repo), "transcript_path": "/Users/me/t.jsonl"}.get(f, "") for f in c.REGISTRY_FIELDS) + "\n")
        subprocess.run(["git", "-C", str(self.repo), *GIT_ID, "add", "--", "."], check=True)
        subprocess.run(["git", "-C", str(self.repo), *GIT_ID, "commit", "-qm", "old install"], check=True)

    def migrate(self, *args, ok=True):
        r = subprocess.run([sys.executable, str(BIN / "migrate"), str(self.repo), *args], capture_output=True,
                           text=True)
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def test_dry_run_changes_nothing(self):
        before = {f: (self.repo / f).read_bytes() for f in files(self.repo) if not (self.repo / f).is_symlink()}
        out = self.migrate("--dry-run").stdout
        self.assertIn("remove    agentops/bin/agent", out)
        after = {f: (self.repo / f).read_bytes() for f in files(self.repo) if not (self.repo / f).is_symlink()}
        self.assertEqual(before, after)

    def test_code_goes_edits_and_records_stay(self):
        out = self.migrate().stdout
        got = files(self.repo)
        for gone in ("agentops/bin/agent", "agentops/lib/agentops_common.py", ".claude/hooks/guard_bash.py",
                     ".claude/agents/lead.md", ".claude/skills/team/SKILL.md", "scripts/verify",
                     "CLAUDE.agent-factory.md", ".codex/rules/agent-factory.rules", ".agents/skills",
                     "agentops/README.md", ".claude/ownership.tsv"):
            self.assertNotIn(gone, got)
        self.assertIn(".claude/skills/triage/SKILL.md", got)  # edited: kept and listed
        self.assertIn(".claude/skills/triage/SKILL.md", out.split("kept,")[1])
        self.assertIn("agentops/ownership.tsv", got)
        self.assertEqual((self.repo / "agentops" / "tickets" / "AF-001-x.md").read_text(), "key: AF-001\n---\nbody\n")
        self.assertIn(f"format = {c.FORMAT}", (self.repo / "agentops" / "config").read_text())

    def test_settings_keep_yours_and_the_project_moves_to_claude_md(self):
        self.migrate()
        settings = json.loads((self.repo / ".claude" / "settings.json").read_text())
        self.assertIn("Read(./.env)", settings["permissions"]["deny"])
        self.assertNotIn(".claude/hooks/run", json.dumps(settings))
        self.assertEqual(settings["hooks"]["Stop"], [{"hooks": [{"type": "command", "command": "my-own-hook"}]}])
        claude_md = (self.repo / "CLAUDE.md").read_text()
        self.assertNotIn("@CLAUDE.agent-factory.md", claude_md)
        self.assertIn("Use tabs.", claude_md)
        self.assertIn("- **What:** a web shop", claude_md)
        self.assertNotIn("agent-factory", (self.repo / "AGENTS.md").read_text() if (self.repo / "AGENTS.md").exists() else "")

    def test_registry_is_split_and_local_files_stop_being_committed(self):
        self.migrate()
        self.assertNotIn("/Users/me", (self.repo / "agentops" / "sessions.tsv").read_text())
        self.assertIn("/Users/me/t.jsonl", (self.repo / "agentops" / "sessions.local.tsv").read_text())
        tracked = subprocess.run(["git", "-C", str(self.repo), "ls-files", "--cached", "agentops/away-minutes"],
                                 capture_output=True, text=True).stdout
        self.assertEqual(tracked, "")
        self.assertTrue((self.repo / "agentops" / "away-minutes").exists())
        self.assertIn("agentops/sessions.local.tsv", (self.repo / ".gitignore").read_text())

    def test_then_af_agent_accepts_the_repo_and_a_second_run_does_nothing(self):
        r = subprocess.run([sys.executable, str(BIN / "agent"), "up"], capture_output=True, text=True,
                           env={**os.environ, "AGENTOPS_MAIN": str(self.repo)})
        self.assertIn("af migrate", r.stderr)  # before: refused
        self.migrate()
        self.assertIn("nothing to do", self.migrate().stdout)
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(self.repo)}):
            self.assertFalse(c.old_install())

    def test_refused_while_the_team_runs(self):
        state = self.repo / "agentops" / "state"
        state.mkdir(exist_ok=True)
        (state / "s-1.json").write_text(json.dumps({"name": "lead", "state": "working", "pid": os.getpid()}))
        r = self.migrate(ok=False)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("lead", r.stderr)
        self.assertTrue((self.repo / "agentops" / "bin" / "agent").exists())


class MigrateBeforeConfig(unittest.TestCase):
    """An install older than agentops/config (config.tsv, or no settings file at all), with an
    edited agentops/bin/agent: migrate takes it, writes the config, and the repo then counts as set up."""

    def old_repo(self, config_tsv: bool) -> Path:
        repo = new_repo(self)
        (repo / "agentops" / "bin").mkdir(parents=True)
        (repo / "agentops" / "bin" / "agent").write_text("#!/bin/sh\n# our own edit\n")
        (repo / "agentops" / "roles.tsv").write_text("lead opus high no claude\n")
        (repo / "agentops" / "tickets").mkdir()
        for n in (1, 2):
            (repo / "agentops" / "tickets" / f"ABC-00{n}-x.md").write_text(f"key: ABC-00{n}\n---\nbody\n")
        if config_tsv:
            (repo / "agentops" / "config.tsv").write_text("# key\tvalue\nticket_prefix\tTASK\n")
        return repo

    def migrate(self, repo, *args):
        r = subprocess.run([sys.executable, str(BIN / "migrate"), str(repo), *args], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def test_prefix_from_the_tickets(self):
        repo = self.old_repo(config_tsv=False)
        self.assertTrue(c.old_install(repo))
        self.assertIn("add       agentops/config", self.migrate(repo, "--dry-run"))
        self.assertFalse((repo / "agentops" / "config").exists())
        out = self.migrate(repo)
        self.assertIn("agentops/bin/agent", out.split("kept,")[1])
        config = (repo / "agentops" / "config").read_text()
        self.assertIn("ticket_prefix = ABC", config)
        self.assertIn(f"format = {c.FORMAT}", config)
        self.assertRegex(config, r"tmux_session = agents-shop-[0-9a-f]{4}\n")
        self.assertTrue((repo / "docs" / "decisions" / "README.md").exists())
        self.assertFalse(c.old_install(repo))  # the edited leftover no longer blocks the team
        self.assertIn("nothing to do", self.migrate(repo))
        with mock.patch.dict(os.environ, {"AGENTOPS_MAIN": str(repo)}):
            self.assertEqual([t["key"] for t in c.all_tickets()], ["ABC-001", "ABC-002"])

    def test_prefix_from_config_tsv(self):
        repo = self.old_repo(config_tsv=True)
        self.migrate(repo)
        self.assertIn("ticket_prefix = TASK", (repo / "agentops" / "config").read_text())
        self.assertFalse((repo / "agentops" / "config.tsv").exists())


class Format(unittest.TestCase):
    def test_a_newer_repo_is_refused(self):
        repo = new_repo(self)
        subprocess.run([sys.executable, str(BIN / "init"), str(repo)], check=True, capture_output=True)
        cfg = repo / "agentops" / "config"
        cfg.write_text(cfg.read_text().replace(f"format = {c.FORMAT}", f"format = {c.FORMAT + 1}"))
        r = subprocess.run([str(BIN / "af"), "ticket", "list"], capture_output=True, text=True, cwd=repo,
                           env={k: v for k, v in os.environ.items() if k != "AGENTOPS_MAIN"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("Update agent-factory", r.stderr)


if __name__ == "__main__":
    unittest.main()
