#!/usr/bin/env python3
"""Build a sample `shop-web` repo set up for agent-factory and a small team's worth of files,
then write what the Python code answers about it, for the Swift golden tests.

  scripts/make-fixtures.py                 refresh Tests/AgentFactoryCoreTests/Fixtures/
  scripts/make-fixtures.py --keep DIR      also leave the whole repo at DIR (a demo repo for the app)

Everything is written through `af` or agentops_common, the same code the hooks use, so the
fixtures have the real formats. Sample content is generic: the made-up shop-web repo, WEB- keys.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

MAC = Path(__file__).resolve().parents[1]
FACTORY = MAC.parent
OUT = MAC / "Tests" / "AgentFactoryCoreTests" / "Fixtures"

ALIVE_PID = 1          # launchd: always alive (kill(1, 0) is EPERM, which counts as alive)
DEAD_PID = 999_999     # above macOS's pid range: never alive


def run(args, cwd, env=None, stdin=None, check=True):
    p = subprocess.run(args, cwd=cwd, env=env, input=stdin, capture_output=True, text=True)
    if check and p.returncode != 0:
        sys.exit(f"{' '.join(map(str, args))} failed:\n{p.stdout}{p.stderr}")
    return p


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--keep", help="leave the repo here")
    a = ap.parse_args()

    tmp = Path(tempfile.mkdtemp(prefix="afapp-fixtures-"))
    repo = Path(a.keep).resolve() if a.keep else tmp / "shop-web"
    if repo.exists():
        shutil.rmtree(repo)
    repo.mkdir(parents=True)
    git = ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    run(["git", "init", "-q", "-b", "main", str(repo)], cwd=tmp)
    home = tmp / "af-home"  # agent-factory's code, outside the repo (~/.agent-factory in real use)
    run([sys.executable, str(FACTORY / "install.py"), "--home", str(home), "--quiet"], cwd=tmp)
    harness = home / "current"
    run([sys.executable, str(harness / "bin" / "init"), str(repo), "--prefix", "WEB", "--protected", "vendor/*"], cwd=tmp)
    (repo / "src" / "cart").mkdir(parents=True)
    (repo / "src" / "cart" / "total.js").write_text("export const total = (xs) => xs.reduce((a, b) => a + b, 0)\n")
    run([*git, "add", "-A"], cwd=repo)
    run([*git, "commit", "-q", "-m", "set up agent-factory"], cwd=repo)

    # a human's environment: no AGENT_* or TMUX, so every command records the actor `human`
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("AGENT_", "AGENTOPS_")) and k not in ("TMUX", "TMUX_PANE")}
    env["AGENTOPS_MAIN"] = str(repo)
    bin_ = harness / "bin"

    def ticket(*args, stdin=None, as_agent=None):
        e = dict(env)
        if as_agent:
            e.update(AGENT_NAME=as_agent[0], AGENT_ROLE=as_agent[1], AGENT_LEAD=as_agent[2] if len(as_agent) > 2 else "")
        return run([str(bin_ / "ticket"), *args], cwd=repo, env=e, stdin=stdin).stdout

    # tickets ------------------------------------------------------------------------------------
    ticket("new", "--type", "epic", "--title", "Checkout v2", "--lead", "lead-web")                     # WEB-001
    ticket("new", "--type", "task", "--title", "Cart total ignores discounts", "--epic", "WEB-001",
           "--priority", "high", "--lead", "lead-web", "--component", "cart",
           "--body-file", "-", stdin="Goal. Apply line discounts before summing.\n\nAcceptance:\n- totals match the price sheet\n")  # WEB-002
    ticket("new", "--type", "task", "--title", "Search box debounce", "--lead", "lead-web")             # WEB-003
    ticket("new", "--type", "bug", "--title", "Checkout button double-submits")                         # WEB-004 (untriaged)
    ticket("new", "--type", "task", "--title", "Rate-limit the orders API", "--lead", "lead-api",
           "--priority", "blocker")                                                                    # WEB-005
    ticket("new", "--type", "chore", "--title", "Bump test runner", "--lead", "lead-api", "--priority", "low")  # WEB-006
    ticket("new", "--type", "spike", "--title", "Payment provider options", "--lead", "lead-web")       # WEB-007
    ticket("new", "--type", "task", "--title", "Old promo banner", "--lead", "lead-web")                # WEB-008

    ticket("assign", "WEB-002", "eng-cart", "--lead", "lead-web")
    ticket("move", "WEB-002", "in-progress")
    ticket("comment", "WEB-002", "--file", "-", stdin="Use the price sheet in docs/prices.csv.\n@eng-cart check rounding.\n")
    ticket("assign", "WEB-003", "eng-search", "--lead", "lead-web")
    ticket("move", "WEB-003", "in-progress")
    ticket("assign", "WEB-005", "eng-api", "--lead", "lead-api")
    ticket("link", "WEB-005", "blocked-by", "WEB-002")
    ticket("move", "WEB-005", "blocked")
    ticket("move", "WEB-008", "wontfix", "--reason", "banner removed by marketing")

    # a handoff for WEB-002 at a real commit on the engineer's branch, then in-review
    run([*git, "checkout", "-q", "-b", "wt/eng-cart"], cwd=repo)
    (repo / "src" / "cart" / "total.js").write_text(
        "export const total = (xs) => xs.reduce((a, x) => a + x.price - (x.discount || 0), 0)\n")
    run([*git, "commit", "-q", "-am", "Cart total applies discounts\n\nTicket: WEB-002\nAgent: eng-cart\nSession: s-cart01"], cwd=repo)
    sha = run(["git", "rev-parse", "HEAD"], cwd=repo).stdout.strip()
    run([*git, "checkout", "-q", "main"], cwd=repo)
    handoff = repo / "agentops" / "handoffs" / "eng-cart" / "WEB-002.md"
    handoff.parent.mkdir(parents=True, exist_ok=True)
    handoff.write_text(f"TICKET: WEB-002\nBRANCH: wt/eng-cart\nCOMMIT: {sha}\nACCEPTANCE: totals match the price sheet\n"
                       "VERIFY: npm test -- cart\nRESULT: VERIFY RESULT: executed=12 passed=12 failed=0 skipped=0\n\n"
                       "Discounts apply per line before the sum.\n")
    ticket("move", "WEB-002", "in-review", as_agent=("eng-cart", "engineer", "lead-web"))
    bad = repo / "agentops" / "handoffs" / "eng-search" / "WEB-003.md"
    bad.parent.mkdir(parents=True, exist_ok=True)
    bad.write_text("TICKET: WEB-3\nCOMMIT: abc123\nVERIFY: npm test\nRESULT: looks good\n")

    # registry and live state, through the hooks' own helpers ------------------------------------
    sys.path.insert(0, str(harness / "lib"))
    os.environ["AGENTOPS_MAIN"] = str(repo)
    for k in [k for k in os.environ if k.startswith("AGENT_")]:
        del os.environ[k]
    import agentops_common as c  # noqa: E402

    sessions = [
        # name, role, sid, lead, ticket, runtime, state, pid, last_action, extra state fields
        ("lead-web", "lead", "s-leadweb", "", "", "claude", "waiting for you", ALIVE_PID,
         "Approval gate: land merges this ticket into main and closes it.",
         {"asked_tool": "toolu_01", "asked_command": "agentops/bin/land WEB-002", "asked_ticket": "WEB-002"}),
        ("lead-api", "lead", "s-leadapi", "", "", "codex", "idle", ALIVE_PID, "Bash agentops/bin/ticket list", {}),
        ("eng-cart", "engineer", "s-cart01", "lead-web", "WEB-002", "claude", "idle", ALIVE_PID, "SendMessage lead-web", {}),
        ("eng-search", "engineer", "s-search1", "lead-web", "WEB-003", "claude", "working", ALIVE_PID, "Edit src/search/box.js", {}),
        ("eng-api", "engineer", "s-api01", "lead-api", "WEB-005", "codex", "idle", ALIVE_PID, "", {}),
        ("eng-pay", "engineer", "s-pay01", "lead-web", "", "claude", "idle", ALIVE_PID, "", {}),
        ("qa", "qa", "s-qa0001", "", "", "claude", "working", DEAD_PID, "Bash scripts/verify", {}),
        ("scrum-master", "scrum-master", "s-scrum1", "", "", "claude", "idle", ALIVE_PID, "", {}),
        ("eng-old", "engineer", "s-old001", "lead-web", "", "claude", "ended", ALIVE_PID, "", {}),
        ("", "human", "s-human01", "", "", "claude", "idle", ALIVE_PID, "Read README.md", {}),
    ]
    for name, role, sid, lead, tkt, runtime, state, pid, last, extra in sessions:
        c.append_registry({"started_at": c.now(), "ended_at": c.now() if state == "ended" else "", "name": name,
                           "role": role, "session_id": sid, "source": "startup", "ticket": tkt,
                           "model": "opus" if role == "lead" else "sonnet", "effort": "high" if role == "lead" else "medium",
                           "cwd": str(repo), "branch": "main", "transcript_path": "", "parent": "", "lead": lead,
                           "runtime": runtime})
        c.write_state(sid, session_id=sid, name=name, role=role, ticket=tkt, state=state, since=c.now(), pid=pid,
                      last_action=last, notes_seen="", **{**c.NOT_ASKED, **extra})
    # an older row for eng-cart: the latest row per name wins
    rows = c.read_registry()
    rows.insert(0, {**[r for r in rows if r["name"] == "eng-cart"][0], "session_id": "s-cart00",
                    "started_at": "2026-01-01T09:00:00+00:00", "ended_at": "2026-01-01T10:00:00+00:00"})
    c.write_registry(rows)
    (c.state_dir() / "s-half.json").write_text('{"state": "work')          # half-written: must not break a parse
    (c.state_dir() / "s-x.4242.tmp").write_text("{}")                     # in-flight write: ignored

    # notes, messages, conversation log, report -----------------------------------------------------
    for who, tkt, text in [("eng-cart", "WEB-002", "Discounts are per line, not per order.\nSee docs/prices.csv."),
                           ("eng-search", "", "Search API returns 429 under load."),
                           ("qa", "WEB-004", "Filed WEB-004: checkout double-submits on slow networks.")]:
        e = dict(env, AGENT_NAME=who, AGENT_ROLE=c.infer_role(who) or "qa")
        run([str(bin_ / "note"), "add", "--file", "-"] + (["--ticket", tkt] if tkt else []), cwd=repo, env=e, stdin=text)
    # WEB-004 was reported by qa, so its note gets the "note + bug" tag
    t4 = next(c.tickets_dir().glob("WEB-004-*.md"))
    t4.write_text(t4.read_text().replace("reporter: human", "reporter: qa"))
    c.log_message("lead-web", "lead-api", "WEB-005 waits on WEB-002; I land it today.")
    c.log_message("scrum-master", "lead-web", "PROPOSE WEB-003 → eng-pay")
    c.log_message("human", "eng-search", "[WEB-003] keep the debounce under 200 ms", " · queued")
    c.inbox_put("eng-search", "human", "keep the debounce under 200 ms", "WEB-003")
    c.log_message("eng-cart", "eng-search", "can you take the rounding part?")
    ident = {"name": "eng-search", "role": "engineer"}
    import importlib.util
    spec = importlib.util.spec_from_file_location("session_events", harness / "hooks" / "session_events.py")
    se = importlib.util.module_from_spec(spec)
    sys.argv = ["session_events.py"]
    spec.loader.exec_module(se)
    se.write_turn(ident, "s-search1", "human", "Start on WEB-003.", ["changed: src/search/box.js", "commit: abc1234 Debounce"], ["Done: debounce is 150 ms."])
    se.write_turn(ident, "s-search1", "message from human", "keep the debounce under 200 ms",
                  ["✗ refused: git push — guard: engineers don't push"], ["Kept it at 150 ms."])
    run([str(bin_ / "report")], cwd=repo, env=env)

    # what the Python code answers ----------------------------------------------------------------
    names = ["lead", "lead-web", "lead2", "eng-cart", "qa-2", "qa", "cto", "scrum-master", "ops-x", "weird", "eng-"]
    tickets = {t["key"]: {k: v for k, v in t.items() if not k.startswith("_")} for t in c.all_tickets()}
    spec_a = importlib.util.spec_from_file_location("assign", bin_ / "assign", loader=None)
    from importlib.machinery import SourceFileLoader
    assign = SourceFileLoader("assign_mod", str(bin_ / "assign")).load_module()
    ticket_mod = SourceFileLoader("ticket_mod", str(bin_ / "ticket")).load_module()
    status_mod = SourceFileLoader("status_mod", str(bin_ / "status")).load_module()
    answers = {
        "repo": "shop-web",
        "commits": [sha],
        "config": c.config(),
        "roles": c.roles(),
        "infer_role": {n: c.infer_role(n) for n in names},
        "latest_by_name": {r["name"]: r["session_id"] for r in c.read_registry() if r["name"]},
        "registry_rows": len(c.read_registry()),
        "tickets": tickets,
        "ticket_bodies": {t["key"]: t["_body"] for t in c.all_tickets()},
        "links": {t["key"]: c.ticket_links(t) for t in c.all_tickets()},
        "notes": c.read_notes(),
        "handoff_problems": {
            "WEB-002": c.handoff_problems(handoff.read_text(), cwd=repo),
            "WEB-003": c.handoff_problems(bad.read_text(), cwd=repo),
        },
        "transitions": {k: sorted(v) for k, v in ticket_mod.TRANSITIONS.items()},
        "engineers": assign.engineers(),
        "waiting_tickets": [t["key"] for t in assign.waiting_tickets()],
        "leads": c.leads(),
        "lead_of": {n: c.lead_of(n) for n in ["eng-cart", "eng-search", "eng-api", "eng-pay", "qa", "lead-web"]},
        "status_states": {(s.get("name") or s["session_id"]): s["state"] for s in status_mod.sessions()},
        "brief": status_mod.brief(),
        "owns": {f"{n} {p}": c.owns(n, p) for n in ["eng-cart", "lead-web"]
                 for p in ["src/cart/total.js", "agentops/tickets/x.md", "vendor/a.js"]},
        "is_protected": {p: c.is_protected(p) for p in ["vendor/a.js", "vendor", "src/vendor/a.js", "src/a.js"]},
        "inbox": {"eng-search": [json.loads(l) for l in c.inbox_path("eng-search").read_text().splitlines()]},
        "away_minutes": status_mod.away_minutes(),
    }

    if OUT.exists():
        shutil.rmtree(OUT)
    OUT.mkdir(parents=True)
    dest = OUT / "shop-web"
    shutil.copytree(repo / "agentops", dest / "agentops", ignore=shutil.ignore_patterns("__pycache__", ".lock-*"))
    text = json.dumps(answers, indent=1, sort_keys=True, default=str).replace(str(repo), "/REPO")
    (OUT / "answers.json").write_text(text + "\n")
    # paths inside the copied files point at the temp repo; make them stable
    for f in dest.rglob("*"):
        if f.is_file():
            try:
                s = f.read_text()
            except UnicodeDecodeError:
                continue
            if str(repo) in s:
                f.write_text(s.replace(str(repo), "/REPO"))
    print(f"fixtures: {OUT}" + (f"\ndemo repo: {repo}" if a.keep else ""))
    if not a.keep:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
