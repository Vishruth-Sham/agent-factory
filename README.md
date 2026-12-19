# agent-factory

<p align="center">
  <img src="docs/media/demo.gif" alt="The Agent Factory Mac app: a team of agents on a live canvas, a lead asking to land a ticket, the review screen, the board and a live terminal" width="900">
</p>
<p align="center"><a href="docs/media/demo.mp4">Watch the full-resolution video</a></p>

A software factory for Claude Code and OpenAI Codex: teams of agent sessions (any number of leads, each with
its own engineers, a scrum master who routes work to free engineers, plus a CTO, QA, ops and debug
on demand) that work a ticket board in parallel, each in its own git worktree and tmux
window, with guard hooks, provenance on every commit, and one human approval per merged ticket.
Each session runs on Claude Code or on the Codex CLI, chosen per role or per session, in one team.

You install it into any git repository. It adds files under `.claude/`, `.codex/`, `.agents/`,
`agentops/` and `scripts/` and touches nothing in your product code. Everything is plain Python 3 standard library plus shell.

```
                         you  ── "resume" / "status" / approve each merge
                          │
          ┌───────────────┴───────────────┐
     ┌──────────┐    SendMessage     ┌──────────┐
     │ lead-web │ ◀────────────────▶ │ lead-api │      leads coordinate with each other
     └────┬─────┘                    └────┬─────┘
   tickets│▲handoffs               tickets│▲handoffs
          ▼│                              ▼│
   eng-login  eng-cart              eng-auth  eng-billing   one worktree + branch each
          └──────────┬───────────────────┘
        shared notes (agentops/bin/note): findings for everyone, never instructions

   scrum-master: "AF-7 is waiting, eng-cart is free. OK, lead-web?" → assigns after the OK
   on demand: cto (ADRs) · qa (questions) · debug (root causes) · ops (the harness itself)
   agentops/tickets/ · handoffs/ · notes.md · worklog/ · conversations/ · sessions.tsv · reports/
```

## The Mac app

Agent Factory for Mac shows one repo's whole team on a live canvas and lets you act on it without a terminal.

- **Agents.** Every lead heads a team lane with its engineers below, wired by curves that flow while an engineer works. Each card shows its status, ticket and the last lines of its terminal, updated live.
- **Waiting for you.** When a lead asks to land a ticket, its card lifts and shows Review. The review screen runs the same pre-checks `land` will, and your yes or no goes straight to the lead.
- **Live terminals.** Click any agent to watch its tmux window on the right, switch to Type to drive it, or pop it out into its own window.
- **Board, Messages, Shared notes, Sessions and Stand-up.** The tracker and the records, read from the same files the agents write.
- **Per repo.** Open several repos; each keeps its own team, tmux session and canvas layout, and nothing crosses between them.

The files under `agentops/` stay the source of truth: the app writes only through `agentops/bin`, and it never merges anything without your click. Build and install it with the Command Line Tools (no Xcode):

```bash
mac/scripts/build-app.sh --install
```

That puts **Agent Factory.app** in Applications. Open it and pick a repo. See [mac/README.md](mac/README.md) for the demo team and development notes.

## What you get

| Piece | What it does |
|---|---|
| **Runtimes** (`roles.tsv`, `agent start … --runtime codex`) | Any role, or any one session, runs on Claude Code or the Codex CLI. Codex sessions get the same rules, role prompts, skills, guards, banner, notes, dashboard and conversation log; messages cross runtimes through `agentops/bin/msg`; the two approval gates use Codex's own prompt. Where Codex can't match is listed in `agentops/README.md` |
| **Roles** (`.claude/agents/`, `agentops/roles.tsv`) | Prompts and model/effort per role: `lead`, `cto`, `qa`, `engineer`, `ops`, `debug`, plus a `reviewer` subagent. Any role can run many sessions (`lead-web`, `lead-api`) |
| **Teams** | Each engineer reports to one lead (recorded at start, shown in its banner and the dashboard); tickets carry their lead; leads message each other to coordinate and land only their own tickets. `status --team` shows the tree |
| **Scrum master** (`agentops/bin/assign`) | An optional role that finds waiting tickets and free engineers, proposes each match to the ticket's lead, assigns after the lead's OK, chases blocked work and gives the stand-up |
| **Shared notes** (`agentops/bin/note`) | Any session posts a finding; every other session sees new notes at its next turn. Information, never instructions |
| **Session launcher** (`agentops/bin/agent`) | Starts and resumes named sessions in one tmux session, one window each; engineers get their own worktree and branch. `up` / `down` bring the whole team back or park it |
| **Ticket tracker** (`agentops/bin/ticket`) | Jira-style tickets as markdown files: types, statuses with allowed transitions, links, comments, history, board. `done` requires the fix commit on main and its verify command passing |
| **Handoffs** | An engineer finishes with a handoff file (commit, verify command, its counted result). A hook rejects one without a real commit and real test counts |
| **Landing** (`agentops/bin/land`) | Reruns the handoff's tests at the handed-off commit, checks the counts match, checks ownership and protected paths, then pushes, opens and merges a PR with `gh`, and closes the ticket. Safe to rerun |
| **Guards** (`.claude/hooks/`) | Refuse reading `.env`, printing the environment, `git add -A`, `commit -a`, force push, tests piped to `tail`, edits to protected paths, commits with secrets or without provenance trailers. Only closing a ticket asks you |
| **Test evidence** (`scripts/verify`) | Runs any suite (pytest, unittest, jest/vitest, node --test), saves the full output to `test-output/`, prints `VERIFY RESULT: executed=… passed=… failed=…`, and fails on zero tests. `--at <sha>` runs it in a throwaway worktree at that commit |
| **Dashboard** (`agentops/bin/status --watch`) | Who is running, on which model, which ticket, who is waiting on you (red after N minutes), crashed or stale sessions, the board |
| **Records** | Every turn of every session is appended to `agentops/conversations/<name>/<date>.md`; messages between sessions to `worklog/`; `who` writes provenance by ticket and session from commit trailers; `report` writes a daily stand-up; `transcripts` backs up and reconciles raw Claude Code transcripts |
| **Skills** (`.claude/skills/`) | `team`, `write-ticket`, `spawn-engineer`, `handoff`, `integrate`, `triage`, `file-bug`, `debug-brief`, `record-decision`, `explore` |

## Requirements

- git, Python 3.10+, and [Claude Code](https://claude.com/claude-code) (`claude` on your PATH)
- For Codex sessions: the [Codex CLI](https://github.com/openai/codex) (`codex` on your PATH, signed
  in), and the repository trusted in Codex once (open `codex` there and say yes), so it loads `.codex/`
- tmux, for the launcher and dashboard
- The GitHub CLI `gh`, signed in, for `land` to open and merge pull requests
- Optional, macOS: iTerm2, so `agent up --open` / `agent attach` show one tab per session

## Install

```bash
git clone https://github.com/Vishruth-Sham/agent-factory.git
./agent-factory/install.py ~/code/my-app --prefix APP --protected "vendor/* third_party/*"
```

- `--prefix` sets the ticket key (`APP-001`); default `AF`.
- `--protected` lists path globs no session may change (vendored code, a supplied spec, golden
  fixtures). The edit guard, the shell guard and `land` all refuse them.
- `--dry-run` lists what would change.

The installer never overwrites a file you already have. It merges instead: its hooks and deny rules
are added to an existing `.claude/settings.json` and `.codex/hooks.json`, its rules go in
`CLAUDE.agent-factory.md` with an `@CLAUDE.agent-factory.md` import added to your `CLAUDE.md` and a
marked section added to your `AGENTS.md`, `.agents/skills` links to `.claude/skills`, and its ignore
lines are appended to `.gitignore`.

Then, in the project:

1. Fill in **The project** in `CLAUDE.agent-factory.md`: what you are building, where the spec
   lives, and the invariants the reviewer must check on every change.
2. Check `agentops/config` (prefix, main branch, remote, protected paths) and `agentops/roles.tsv`
   (models and efforts).
3. Commit the new files (`git add .claude .codex .agents agentops scripts CLAUDE.md CLAUDE.agent-factory.md AGENTS.md WORKLOG.md docs .gitignore`).
4. Start the team: `agentops/bin/agent up --open`, or open Claude Code in the repo and say "resume".

Upgrade later with `./agent-factory/install.py ~/code/my-app --upgrade`: it replaces the harness's
code (hooks, scripts, role prompts, skills) and keeps your config, roles, tickets and records.

## Everyday use

Talk to a lead in its tmux window:

> "Plan the CSV export feature into tickets and start engineers on them."

It writes tickets (`agentops/bin/ticket new …`), starts an engineer per ticket
(`agentops/bin/agent start eng-export --ticket APP-004`), and each engineer works in
`.worktrees/eng-export` on branch `wt/eng-export`. Engineers report to the lead that started them. When one hands off, its lead runs
`land APP-004 --dry-run`, has the `reviewer` subagent review the diff, then runs `land APP-004`.
That run is the one thing you approve: it merges the PR and closes the ticket.

Useful commands (all under `agentops/bin/`):

```bash
agent up --open            # morning: the leads + everyone with active work, dashboard, needs-me window
agent start lead-api       # a second lead with its own team; leads message each other to coordinate
agent start scrum-master   # routes waiting tickets to free engineers, with each lead's OK
agent start eng-3 --runtime codex --ticket APP-7   # one engineer on Codex, in the same team
msg eng-3 "APP-7 is yours" # message any session, Claude or Codex
assign status              # what waits for an engineer, and who is free on each team
agent start cto            # on-demand roles: cto, qa, debug, ops
agent resume eng-export    # same conversation, same worktree
agent down --checkpoint    # ask every session to note where it stopped; then `agent down`
status --watch             # dashboard;  status --needs-me  only what waits on you;  status --team  the teams
note add "API pages from 0"  # share a finding with every session;  note list  read them
ticket board               # the board;  ticket list --untriaged  new bugs
report --print             # today's stand-up from files only
who                        # agentops/who-did-what.md: provenance by ticket and session
transcripts check          # every session has a transcript, every commit trailer a session
```

Engineers run tests through `scripts/verify --name <area> -- <your test command>`, so every claim
of "passes" carries an executed count that the lead can rerun at the same commit.

## Customise

- **Roles:** add a line to `agentops/roles.tsv` and a prompt at `.claude/agents/<role>.md`.
- **Runtimes:** the `runtime` column of `roles.tsv` (`claude` or `codex`); Codex model, sandbox,
  approvals and hook trust in `agentops/config` (`codex_*`).
  Session names starting `eng-` default to the `engineer` role.
- **Who may edit what:** `.claude/ownership.tsv` (`land` checks every diff against it; by default
  the codebase is open to everyone but `ops`, which edits only the harness).
- **Gates:** `guard_bash.py` asks only before `land` and `ticket move … done`. Add your own `ask`
  or `deny` rules there.
- **Away threshold:** minutes before the dashboard turns a waiting session red, in `agentops/away-minutes`.

## Limits

The guards match command text. They catch accidents, not a determined session: a script that writes
files from inside is invisible to them, which is why `land` rechecks the whole diff. Hooks and
`ownership.tsv` are read from the main checkout, so a fix to them reaches running engineers only once
it is on main.

## Develop

```bash
python3 -m unittest discover -s tests
```

The tests install `template/` into a throwaway git repository and run the hooks and scripts there.
`template/` is exactly what `install.py` copies.
