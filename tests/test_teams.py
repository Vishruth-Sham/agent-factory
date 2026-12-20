"""Several leads, each with its own engineers; leads coordinate; everyone shares notes."""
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

from support import BIN, HARNESS, HOOKS, LIB, ROOT



def load(name):
    loader = SourceFileLoader(f"bin_{name}_teams", str(BIN / name))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


class Project(unittest.TestCase):
    """A fresh main checkout per test, with the installed roles.tsv."""

    def setUp(self):
        self.main = Path(tempfile.mkdtemp())
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.main)], check=True)
        (self.main / "agentops").mkdir()
        shutil.copy(ROOT / "agentops" / "roles.tsv", self.main / "agentops" / "roles.tsv")
        shutil.copy(ROOT / "agentops" / "config", self.main / "agentops" / "config")
        self.base = {k: v for k, v in os.environ.items() if not k.startswith("AGENT") and k != "TMUX_PANE"}
        self.base["AGENTOPS_MAIN"] = str(self.main)
        self.addCleanup(shutil.rmtree, self.main, ignore_errors=True)

    def env(self, name="", role="", lead="", ticket=""):
        return {**self.base, "AGENT_NAME": name, "AGENT_ROLE": role, "AGENT_LEAD": lead, "AGENT_TICKET": ticket}

    def run_bin(self, name, *args, who=("", ""), lead="", stdin="", ok=True):
        r = subprocess.run([sys.executable, str(BIN / name), *args], input=stdin, capture_output=True,
                           text=True, env=self.env(*who, lead=lead))
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def start(self, name, role, lead="", sid=None, ticket=""):
        """What SessionStart records for a session launched by af agent."""
        payload = {"session_id": sid or f"{name}-0000-0000", "source": "startup", "cwd": str(self.main),
                   "transcript_path": ""}
        env = self.env(name, role, lead, ticket)
        r = subprocess.run([sys.executable, str(HOOKS / "session_events.py"), "SessionStart"],
                           input=json.dumps(payload), capture_output=True, text=True, env=env, check=True)
        return json.loads(r.stdout)["hookSpecificOutput"]["additionalContext"] if r.stdout else ""

    def prompt(self, name, role, lead=""):
        payload = {"session_id": f"{name}-0000-0000", "cwd": str(self.main)}
        r = subprocess.run([sys.executable, str(HOOKS / "session_events.py"), "UserPromptSubmit"],
                           input=json.dumps(payload), capture_output=True, text=True,
                           env=self.env(name, role, lead), check=True)
        return json.loads(r.stdout)["hookSpecificOutput"]["additionalContext"] if r.stdout else ""

    def ticket_field(self, key, field):
        text = next((self.main / "agentops" / "tickets").glob(f"{key}-*.md")).read_text()
        return next(line.split(":", 1)[1].strip() for line in text.splitlines() if line.startswith(field + ":"))


class RoleNames(unittest.TestCase):
    ROLES = {"lead": {}, "engineer": {}, "qa": {}, "cto": {}, "scrum-master": {}}

    def test_any_role_can_have_many_sessions(self):
        agent = load("agent")
        for name, role in [("lead", "lead"), ("lead-web", "lead"), ("lead2", "lead"), ("lead-api.v2", "lead"),
                           ("eng-api", "engineer"), ("qa-2", "qa"), ("cto-infra", "cto"),
                           ("scrum-master", "scrum-master"), ("scrum-master-2", "scrum-master")]:
            self.assertEqual(agent.c.infer_role(name, self.ROLES), role, name)

    def test_unknown_names_have_no_role(self):
        agent = load("agent")
        for name in ("leader", "webby", "leadweb", "qa-"):
            self.assertEqual(agent.c.infer_role(name, self.ROLES), "", name)


class LeadsAndEngineers(Project):
    def test_an_engineer_started_by_a_lead_reports_to_it(self):
        agent = load("agent")
        with mock.patch.dict(os.environ, self.env("lead-web", "lead"), clear=True):
            self.assertEqual(agent.lead_for("eng-cart", "engineer", None, None), "lead-web")
            self.assertEqual(agent.lead_for("eng-cart", "engineer", None, "lead-api"), "lead-api")
            self.assertEqual(agent.lead_for("lead-api", "lead", None, None), "")

    def test_banner_names_the_lead_and_the_lead_sees_its_team_and_the_other_leads(self):
        self.start("lead-web", "lead")
        self.start("lead-api", "lead")
        banner = self.start("eng-cart", "engineer", lead="lead-web")
        self.start("eng-auth", "engineer", lead="lead-api")
        self.assertIn("Your lead: **lead-web**", banner)
        web = self.start("lead-web", "lead", sid="lead-web-1111")
        self.assertIn("Your engineers: eng-cart.", web)
        self.assertNotIn("eng-auth", web)
        self.assertIn("Other leads: lead-api", web)

    def test_tickets_carry_their_lead(self):
        key = self.run_bin("ticket", "new", "--title", "Cart", who=("lead-web", "lead")).stdout.split()[0]
        self.assertEqual(self.ticket_field(key, "lead"), "lead-web")
        bug = self.run_bin("ticket", "new", "--type", "bug", "--title", "Bug", who=("eng-cart", "engineer"),
                           lead="lead-web").stdout
        self.assertIn("Tell lead-web", bug)
        self.run_bin("ticket", "assign", key, "eng-auth", "--lead", "lead-api", who=("lead-web", "lead"))
        self.assertEqual(self.ticket_field(key, "lead"), "lead-api")
        listed = self.run_bin("ticket", "list", "--lead", "lead-api").stdout
        self.assertIn(key, listed)
        self.assertNotIn("Bug", listed)

    def test_each_lead_sees_its_own_problems_and_unowned_ones(self):
        self.run_bin("ticket", "new", "--type", "bug", "--title", "web bug", "--lead", "lead-web")
        self.run_bin("ticket", "new", "--type", "bug", "--title", "api bug", "--lead", "lead-api")
        self.run_bin("ticket", "new", "--type", "bug", "--title", "nobody's bug")
        web = self.run_bin("status", "--brief", "--lead", "lead-web").stdout
        self.assertIn("web bug", web)
        self.assertIn("nobody's bug", web)
        self.assertNotIn("api bug", web)
        self.assertIn("api bug", self.run_bin("status", "--brief").stdout)

    def test_team_view_groups_engineers_under_their_leads(self):
        self.start("lead-web", "lead")
        self.start("lead-api", "lead")
        self.start("eng-cart", "engineer", lead="lead-web")
        self.start("eng-auth", "engineer", lead="lead-api")
        tree = self.run_bin("status", "--team").stdout.splitlines()
        self.assertLess(tree.index(next(l for l in tree if l.startswith("lead-web"))),
                        tree.index(next(l for l in tree if "eng-cart" in l)))
        web_block = tree[tree.index(next(l for l in tree if l.startswith("lead-web"))):
                         tree.index(next(l for l in tree if l.startswith("lead-api")))]
        self.assertFalse(any("eng-auth" in l for l in web_block))

    def test_a_lead_cannot_land_another_leads_ticket(self):
        key = self.run_bin("ticket", "new", "--title", "Auth", who=("lead-api", "lead")).stdout.split()[0]
        r = self.run_bin("land", key, "--dry-run", who=("lead-web", "lead"), ok=False)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("led by lead-api", r.stderr)


class ScrumMaster(Project):
    def finish(self, name):
        payload = {"session_id": f"{name}-0000-0000", "cwd": str(self.main), "transcript_path": ""}
        subprocess.run([sys.executable, str(HOOKS / "session_events.py"), "Stop"], input=json.dumps(payload),
                       capture_output=True, text=True, env=self.env(name, "engineer"), check=True)

    def test_status_matches_waiting_tickets_with_free_engineers_on_the_same_team(self):
        self.start("lead-web", "lead")
        self.start("eng-cart", "engineer", lead="lead-web")
        self.start("eng-auth", "engineer", lead="lead-api")
        self.finish("eng-cart")
        self.finish("eng-auth")
        busy = self.run_bin("ticket", "new", "--title", "auth work", "--lead", "lead-api").stdout.split()[0]
        self.run_bin("ticket", "assign", busy, "eng-auth", "--lead", "lead-api")
        self.run_bin("ticket", "move", busy, "in-progress")
        waiting = self.run_bin("ticket", "new", "--title", "cart work", "--lead", "lead-web").stdout.split()[0]
        api = self.run_bin("ticket", "new", "--title", "api work", "--lead", "lead-api").stdout.split()[0]
        orphan = self.run_bin("ticket", "new", "--title", "orphan work").stdout.split()[0]
        brief = self.run_bin("assign", "status", "--brief").stdout
        self.assertIn(f"{waiting} (lead-web) could go to: eng-cart — propose it to lead-web", brief)
        self.assertIn(f"{api} (lead-api): no free engineer on that team — ask lead-api", brief)
        self.assertIn(f"{orphan} has no lead", brief)
        board = self.run_bin("assign", "status").stdout
        self.assertIn("eng-cart         FREE", board)
        self.assertIn(f"eng-auth         {busy}", board)

    def test_the_scrum_master_gets_the_assignment_brief_each_turn(self):
        self.run_bin("ticket", "new", "--title", "cart work", "--lead", "lead-web")
        banner = self.start("scrum-master", "scrum-master")
        self.assertIn("assign only after its OK", banner)
        self.assertIn("waiting for an engineer", self.prompt("scrum-master", "scrum-master"))

    def test_only_a_lead_lands(self):
        key = self.run_bin("ticket", "new", "--title", "x", "--lead", "lead-web").stdout.split()[0]
        r = self.run_bin("land", key, "--dry-run", who=("scrum-master", "scrum-master"), ok=False)
        self.assertIn("only a lead lands", r.stderr)


class SharedNotes(Project):
    def test_a_note_reaches_every_other_session_once(self):
        for name, role in [("lead-web", "lead"), ("eng-cart", "engineer"), ("eng-auth", "engineer")]:
            self.start(name, role)
        self.run_bin("note", "add", "--file", "-", stdin="the users API pages from 0\nnot 1",
                     who=("eng-cart", "engineer"))
        seen = self.prompt("eng-auth", "engineer")
        self.assertIn("eng-cart", seen)
        self.assertIn("the users API pages from 0", seen)
        self.assertIn("not instructions", seen)
        self.assertNotIn("the users API", self.prompt("eng-auth", "engineer"))  # read once
        self.assertNotIn("the users API", self.prompt("eng-cart", "engineer"))  # not your own
        self.assertIn("the users API", self.prompt("lead-web", "lead"))

    def test_list_filters_and_keeps_multiline_text(self):
        self.run_bin("note", "add", "one", "--ticket", "af-1", who=("eng-cart", "engineer"))
        self.run_bin("note", "add", "--file", "-", stdin="two\nlines", who=("eng-auth", "engineer"))
        everything = self.run_bin("note", "list").stdout
        self.assertIn("eng-cart [AF-1]: one", everything)
        self.assertIn("two\n    lines", everything)
        self.assertNotIn("one", self.run_bin("note", "list", "--from", "eng-auth").stdout)
        self.assertNotIn("two", self.run_bin("note", "list", "--ticket", "AF-1").stdout)

    def test_an_empty_note_is_refused(self):
        r = self.run_bin("note", "add", "--file", "-", stdin="  \n", ok=False)
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse((self.main / "agentops" / "notes.md").exists())


if __name__ == "__main__":
    unittest.main()
