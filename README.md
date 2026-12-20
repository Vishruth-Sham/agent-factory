# agent-factory

<p align="center">
  <img src="docs/media/demo.gif" alt="The Agent Factory Mac app: a team of agents on a live canvas, a lead asking to land a ticket, the review screen, the board and a live terminal" width="900">
</p>
<p align="center"><a href="docs/media/demo.mp4">Watch the full-resolution video</a></p>

A software factory for Claude Code: teams of agent sessions (any number of leads, each with
its own engineers, a scrum master who routes work to free engineers, plus a CTO, QA, ops and debug
on demand) that work a ticket board in parallel, each in its own git worktree and tmux
window, with guard hooks, provenance on every commit, and one human approval per merged ticket.

agent-factory lives in `~/.agent-factory` (the Mac app installs and updates it), not in your repo.
It runs on any git repository; the repo keeps only the team's records (tickets, transcripts, logs)
and a few settings files under `agentops/`, and nothing in your product code changes. Everything is
plain Python 3 standard library plus shell, run as one command: `af`.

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
        shared notes (af note): findings for everyone, never instructions

   scrum-master: "AF-7 is waiting, eng-cart is free. OK, lead-web?" → assigns after the OK
   on demand: cto (ADRs) · qa (questions) · debug (root causes) · ops (the team's settings)
   agentops/tickets/ · handoffs/ · notes.md · worklog/ · conversations/ · sessions.tsv · reports/
```

## The Mac app

Agent Factory for Mac shows one repo's whole team on a live canvas and lets you act on it without a terminal.

- **Agents.** Every lead heads a team lane with its engineers below, wired by curves that flow while an engineer works. Each card shows its status, ticket and the last lines of its terminal, updated live.
- **Waiting for you.** When a lead asks to land a ticket, its card lifts and shows Review. The review screen runs the same pre-checks `land` will, and your yes or no goes straight to the lead.
- **Live terminals.** Click any agent to watch its tmux window on the right, switch to Type to drive it, or pop it out into its own window.
- **Board, Messages, Shared notes, Sessions and Stand-up.** The tracker and the records, read from the same files the agents write.
- **Per repo.** Open several repos; each keeps its own team, tmux session and canvas layout, and nothing crosses between them.

The files under `agentops/` stay the source of truth: the app writes only through `af`, and it never merges anything without your click. It installs agent-factory into `~/.agent-factory` when it opens, and a repo that isn't set up gets a **Set Up** button. Build and install it with the Command Line Tools (no Xcode):

```bash
mac/scripts/build-app.sh --install
```

That puts **Agent Factory.app** in Applications. Open it and pick a repo. See [mac/README.md](mac/README.md) for the demo team and development notes.

## What you get

| Piece | What it does |
|---|---|
| **Roles** (plugin roles `agent-factory:<role>`, `agentops/roles.tsv`) | Prompts and model/effort per role: `lead`, `cto`, `qa`, `engineer`, `ops`, `debug`, plus a `reviewer` subagent. Any role can run many sessions (`lead-web`, `lead-api`) |
| **Teams** | Each engineer reports to one lead (recorded at start, shown in its banner and the dashboard); tickets carry their lead; leads message each other to coordinate and land only their own tickets. `af status --team` shows the tree |
| **Scrum master** (`af assign`) | An optional role that finds waiting tickets and free engineers, proposes each match to the ticket's lead, assigns after the lead's OK, chases blocked work and gives the stand-up |
| **Shared notes** (`af note`) | Any session posts a finding; every other session sees new notes at its next turn. Information, never instructions |
| **Session launcher** (`af agent`) | Starts and resumes named sessions in one tmux session, one window each; engineers get their own worktree and branch. `up` / `down` bring the whole team back or park it |
| **Ticket tracker** (`af ticket`) | Jira-style tickets as markdown files: types, statuses with allowed transitions, links, comments, history, board. `done` requires the fix commit on main and its verify command passing |
| **Handoffs** | An engineer finishes with a handoff file (commit, verify command, its counted result). A hook rejects one without a real commit and real test counts |
| **Landing** (`af land`) | Reruns the handoff's tests at the handed-off commit, checks the counts match, checks ownership and protected paths, then pushes, opens and merges a PR with `gh`, and closes the ticket. Safe to rerun |
| **Guards** (hooks, added at launch) | Refuse reading `.env`, printing the environment, `git add -A`, `commit -a`, force push, tests piped to `tail`, edits to protected paths, commits with secrets or without provenance trailers. Only closing a ticket asks you |
| **Test evidence** (`af verify`) | Runs any suite (pytest, unittest, jest/vitest, node --test), saves the full output to `test-output/`, prints `VERIFY RESULT: executed=… passed=… failed=…`, and fails on zero tests. `--at <sha>` runs it in a throwaway worktree at that commit |
| **Dashboard** (`af status --watch`) | Who is running, on which model, which ticket, who is waiting on you (red after N minutes), crashed or stale sessions, the board |
| **Records** | Every turn of every session is appended to `agentops/conversations/<name>/<date>.md`; messages between sessions to `worklog/`; `who` writes provenance by ticket and session from commit trailers; `report` writes a daily stand-up; `transcripts` backs up and reconciles raw Claude Code transcripts |
| **Skills** (plugin skills `agent-factory:<name>`) | `team`, `write-ticket`, `spawn-engineer`, `handoff`, `integrate`, `triage`, `file-bug`, `debug-brief`, `record-decision`, `explore` |

## Requirements

- git, Python 3.10+, and [Claude Code](https://claude.com/claude-code) (`claude` on your PATH)
- tmux, for the launcher and dashboard
- The GitHub CLI `gh`, signed in, for `land` to open and merge pull requests
- Optional, macOS: iTerm2, so `af up --open` / `af attach` show one tab per session

## Install

The Mac app installs agent-factory for you: it carries the code and copies it into
`~/.agent-factory` every time it opens (only when the version changed). Without the app:

```bash
git clone https://github.com/Vishruth-Sham/agent-factory.git
./agent-factory/install.py                     # → ~/.agent-factory, with ~/.agent-factory/bin/af
export PATH="$HOME/.agent-factory/bin:$PATH"   # once, in ~/.zshrc
```

Rerun `install.py` after a `git pull` to update. Every session picks the update up at its next hook.

## Set up a repo

```bash
cd ~/code/my-app
af init --prefix APP --protected "vendor/* third_party/*"
```

- `--prefix` sets the ticket key (`APP-001`); default `AF`.
- `--protected` lists path globs no session may change (vendored code, a supplied spec, golden
  fixtures). The edit guard, the shell guard and `land` all refuse them.
- `--dry-run` lists what would change.

`af init` writes no code. It adds the team's settings (`agentops/config`, `roles.tsv`,
`ownership.tsv`), empty record folders, `WORKLOG.md`, `docs/decisions/` and a few `.gitignore`
lines, and never overwrites a file you have. In the Mac app, opening a repo that isn't set up offers
**Set Up**, which runs the same command.

Then:

1. Describe the project in your `CLAUDE.md`: what you are building, where the spec lives, and the
   invariants the reviewer must check on every change.
2. Check `agentops/config` (prefix, main branch, remote, protected paths) and `agentops/roles.tsv`
   (models and efforts).
3. Commit `agentops/`, `WORKLOG.md`, `docs/` and `.gitignore`.
4. Start the team: `af up --open`.

### What lives where

| | Where | Committed |
|---|---|---|
| agent-factory: `af`, hooks, role prompts, skills, the rules | `~/.agent-factory/current` | no (not in the repo) |
| The team's settings: `config`, `roles.tsv`, `ownership.tsv` | `agentops/` | yes |
| Records: tickets, handoffs, worklogs, conversations, notes, reports, `sessions.tsv` | `agentops/` | yes |
| This machine only: `sessions.local.tsv` (session folders, transcript paths), `away-minutes`, `transcript-dirs.txt` | `agentops/` | no (gitignored) |
| Runtime: live state, inboxes, locks; worktrees | `agentops/state/`, `.worktrees/` | no (gitignored) |

Sessions get agent-factory at launch, not from files in the repo: `af agent` starts Claude Code
with the harness as a plugin (`--plugin-dir`), its hooks and deny rules (`--settings`, added to your
own `.claude/settings.json`) and its rules (`--append-system-prompt-file`). To start Claude Code by
hand with the same guards and logging, use `af claude`; plain `claude` in the repo gets none of them.

### Moving a repo set up with an older version

Versions before 2.0 copied the code into the repo. `af migrate --dry-run` lists what changes, and
`af migrate` (or **Migrate** in the Mac app) does it: it removes the old code (files you edited are
kept and listed), takes agent-factory's hooks out of `.claude/settings.json` (your settings and the
`.env` deny rules stay), moves the project section of `CLAUDE.agent-factory.md` into `CLAUDE.md`,
moves `.claude/ownership.tsv` to `agentops/`, and splits `sessions.tsv`. Records are never touched.
Stop the team first (it refuses while sessions run), then commit the result as one change.

## Everyday use

Talk to a lead in its tmux window:

> "Plan the CSV export feature into tickets and start engineers on them."

It writes tickets (`af ticket new …`), starts an engineer per ticket
(`af agent start eng-export --ticket APP-004`), and each engineer works in
`.worktrees/eng-export` on branch `wt/eng-export`. Engineers report to the lead that started them. When one hands off, its lead runs
`af land APP-004 --dry-run`, has the `reviewer` subagent review the diff, then runs `af land APP-004`.
That run is the one thing you approve: it merges the PR and closes the ticket.

Useful commands (`af help` lists them all):

```bash
af up --open               # morning: the leads + everyone with active work, dashboard, needs-me window
af start lead-api          # a second lead with its own team; leads message each other to coordinate
af start scrum-master      # routes waiting tickets to free engineers, with each lead's OK
af msg eng-3 "APP-7 is yours"  # message any session; it waits in the inbox if the session isn't running
af assign status           # what waits for an engineer, and who is free on each team
af start cto               # on-demand roles: cto, qa, debug, ops
af resume eng-export       # same conversation, same worktree
af down --checkpoint       # ask every session to note where it stopped; then `af down`
af status --watch          # dashboard;  --needs-me  only what waits on you;  --team  the teams
af note add "API pages from 0"  # share a finding with every session;  af note list  read them
af ticket board            # the board;  af ticket list --untriaged  new bugs
af report --print          # today's stand-up from files only
af who                     # agentops/who-did-what.md: provenance by ticket and session
af transcripts check       # every session has a transcript, every commit trailer a session
af claude                  # Claude Code by hand, with the team's guards and logging
```

Engineers run tests through `af verify --name <area> -- <your test command>`, so every claim
of "passes" carries an executed count that the lead can rerun at the same commit.

## Customise

- **Models and efforts:** `agentops/roles.tsv`. Session names starting `eng-` default to the
  `engineer` role. Role prompts and skills are agent-factory's; per-repo overrides aren't supported yet.
- **Who may edit what:** `agentops/ownership.tsv` (`land` checks every diff against it; by default
  the codebase is open to everyone but `ops`, which edits only the team's settings).
- **Your own Claude Code settings:** keep them in the repo's `.claude/settings.json`; agent-factory's
  hooks and deny rules are added on top at launch.
- **Away threshold:** minutes before the dashboard turns a waiting session red, in `agentops/away-minutes`.

## Codex

Codex sessions are parked in 2.0: they need `.codex/` and `AGENTS.md` inside the repo, which
agent-factory no longer writes. `af agent` refuses `--runtime codex` for now; the Codex code stays
for the pass that brings it back.

## Limits

The guards match command text. They catch accidents, not a determined session: a script that writes
files from inside is invisible to them, which is why `land` rechecks the whole diff. `ownership.tsv`
and `config` are read from the main checkout, so a change to them reaches running engineers only
once it is on main.

## Develop

```bash
python3 -m unittest discover -s tests
```

- `harness/` is agent-factory itself: what `install.py` copies to `~/.agent-factory/versions/<id>`.
  It is a Claude Code plugin (`.claude-plugin/`, `agents/`, `skills/`) plus `bin/` (`af` and its
  commands), `hooks/`, `lib/`, `settings.json` and `rules.md`.
- `harness/repo-template/` is what `af init` writes into a repo.
- The tests install `harness/` into a throwaway home, set up a throwaway repo with `af init`, and run
  the hooks and commands there.
- `tools/known_files.py` rebuilt `harness/lib/known_files.tsv`, the code files of pre-2.0 installs
  that `af migrate` may remove.
