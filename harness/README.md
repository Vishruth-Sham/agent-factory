# agent-factory: how the team runs

If this file and a command disagree, the command is right: fix this file.

agent-factory's code lives in `~/.agent-factory` (`current` is the version in use; the Mac app
installs and updates it). Every command is `af <command>`; `af help` lists them. A repo holds only
the team's records and settings, in `agentops/`. Paths below without a folder are in `agentops/`.

## Roles

Models and efforts are set only in `roles.tsv`. Role prompts are agent-factory's (`agents/` in
`~/.agent-factory/current`), loaded as the plugin roles `agent-factory:<role>`.

| Role | Default model · effort | Does | Folder |
|---|---|---|---|
| `lead`, `lead-<area>` | Opus · medium | Tickets, starts its engineers, reviews, merges its tickets, WORKLOG | main checkout |
| `cto` | Opus · high | Architecture and ADRs, when you call it | main checkout |
| `qa` | Opus · medium | Answers questions; may propose ADRs | main checkout |
| `eng-<area>` | Opus · medium; Sonnet · high for very small tickets | One ticket | `.worktrees/<name>`, branch `wt/<name>` |
| `ops` | Opus · medium | The team's settings, the repo's own `.claude/` | own worktree |
| `debug` | Opus · medium | Root cause and fix brief | main checkout |
| `scrum-master` | Sonnet · medium | Matches waiting tickets to free engineers (lead's OK), chases blocked work, stand-up | main checkout |
| `reviewer` | Opus · high (subagent `agent-factory:reviewer` of the lead, skill `agent-factory:integrate`) | Reviews a handoff | n/a |

Roles are agent-factory's; a repo can't add or override one yet. Any role can have many
sessions: a session named `<role>-<anything>` gets that role (`lead-web`, `qa-2`), and
`eng-<anything>` gets `engineer`, unless you pass `--role`.

## Teams

Several leads can run at once, each with its own engineers:

```
lead-web ── eng-login, eng-cart, eng-search
lead-api ── eng-auth, eng-billing
```

- An engineer reports to the lead that started it (`af agent start … --lead` to choose); it is in the
  registry, the dashboard's LEAD column and the engineer's banner. `status --team` shows the tree.
- Tickets carry `lead:` (`ticket new --lead`, `ticket assign … --lead`; default: the lead running
  the command). `ticket list --lead <name>` filters by it.
- Each lead's per-turn "needs your attention" block covers its own team and tickets, plus anything
  no lead owns. A lead lands only its own tickets, and real `land` runs take turns.
- Leads talk to each other with `SendMessage`; their banners list the other leads. `af msg`
  also reaches a session that isn't running yet (it waits in the inbox).
- `af answer <name> approve|deny [--expect TEXT]` answers a Claude Code approval prompt from
  outside the terminal (the Mac app's Approve / Deny buttons). It reads the prompt from the agent's
  pane in this repo's tmux session, presses the one-time "Yes" or the "No" by number, and refuses,
  sending nothing, when no such prompt is on screen. `--show` prints the prompt.
- **Scrum master** (`af agent start scrum-master`, optional): `af assign status` lists waiting tickets
  and each team's free and busy engineers. It proposes a match to the ticket's lead, and after the
  lead's OK runs `ticket assign` and messages the engineer. It never starts sessions or lands.
- **Shared notes** (`af note add "…"`, `note list`, `note unread`; stored in `notes.md`): findings
  for everyone. Each session sees notes it hasn't read at its next turn. Information only: work
  moves through tickets and leads.

## Start, stop, watch

Say "resume", "shut down", "start the cto" or "status" to a lead (skill `agent-factory:team`), or run:

| Command (`af …`) | Effect |
|---|---|
| `agent start <name> --ticket AF-N [--lead L]` | New session in its own tmux window (`lead-web` starts another lead) |
| `agent resume <name>` | Same conversation. Model and effort come from `roles.tsv`; engineers keep the ones they were started with |
| `agent up [--open]` | Resumes the lead, sessions with active tickets and sessions left open; `--open` opens iTerm (macOS) |
| `agent down --checkpoint` | Asks every live session to note where it stopped |
| `agent down` | Backs up transcripts, writes the report, detaches. Sessions keep running |
| `agent attach` | Attach to this repo's tmux session (`tmux_session` in `config`, default `agents`; iTerm: one tab per session) |
| `status [--watch] [--needs-me] [--team]` | Dashboard. MODEL is the model of the latest reply; effort is the launch value. `--team`: each lead and its engineers |
| `claude [args]` | Claude Code started by hand, with the team's guards, skills, rules and conversation log (plain `claude` gets none of them) |

`af up`, `af down`, `af start`, `af resume`, `af attach`, `af open` and `af list` are short for
`af agent …`.

### How a session gets agent-factory

`af agent` starts each session with `--plugin-dir ~/.agent-factory/current` (role prompts and
skills), `--settings ~/.agent-factory/current/settings.json` (hooks and `.env` deny rules, added to
the repo's own `.claude/settings.json`, which keeps working), `--append-system-prompt-file
…/rules.md` (the rules; subagents get them from the `SubagentStart` hook), and `AF_HOME` and `af`
on its `PATH`. Hooks run from `current`, so an update reaches running sessions at their next hook.

## Codex sessions

Parked in this version. A Codex session needs `.codex/` and `AGENTS.md` inside the repo, which
agent-factory no longer writes, so `af agent` refuses `--runtime codex` and roles whose runtime is
`codex`. The Codex code (hooks, guards, launcher) is kept for the pass that brings it back.

## From ticket to merge

1. `ticket new` (skill `write-ticket`): owned paths, acceptance criteria, verify command.
2. The lead starts the engineer (skill `spawn-engineer`).
3. Engineer: `in-progress`, commits with `Ticket:`, `Agent:`, `Session:` trailers.
4. Handoff in `handoffs/<name>/<TICKET>.md` (COMMIT, VERIFY, RESULT with counts), then `in-review`.
5. Lead (skill `integrate`): `af land <key> --dry-run` (tests at the handed-off commit, ownership,
   protected paths), then the `reviewer` subagent.
6. `af land <key>` asks you once (it closes the ticket), then pushes, opens and merges a PR with
   `gh`, updates main, closes the ticket (`done` needs the tests passing on main) and refreshes the
   records. Safe to rerun.

`ticket` sends no messages: `new` and `assign` only print a reminder. Each lead also gets a "needs
your attention" list (untriaged, blocked, stale, waiting for review) on every turn.

## What the guards do

| Guard | Refuses | Asks you |
|---|---|---|
| `guard_ownership.py` (Edit, Write) | `.env` files, protected paths, direct ticket edits | nothing |
| `guard_bash.py` (shell) | commands touching `.env`, printing the environment, `git add -A`/`.`, `commit -a`, tests piped to `tail`/`head`, force push, shell writes to protected paths, commits with secrets or missing trailers, commits in a folder it can't tell | closing a ticket: a real `af land` run, `af ticket move <key> done` / `af ticket close <key>`, in any wrapper. It also refuses running an `af` that is not agent-factory's (a file of that name in the repo) |

Sessions you start by hand have no trailer rule; the other shell rules still apply.

**Known gaps**
- A shell command that writes into `agentops/` (a script, a redirect) is **not**
  caught: the ownership guard only sees Edit and Write. `land` checks the whole diff instead.
- The shell guard follows `git -C` and `cd`; when it can't tell the folder (`$VAR`), it refuses
  the commit. Git run from inside a script or an alias is not seen.
- Both guards match text. They stop accidents, not a determined session.

Other hooks: `session_events.py` (session registry, banner, dashboard state, conversation log,
transcript backup on exit, rules for subagents) and `post_tool.py` (checks handoffs, logs sent
messages). They do nothing in a repo that isn't set up (no `agentops/config`). `ownership.tsv` and
`config` are read from the repo's **main checkout**, so a settings change applies once it is on main.

## Records

| What | Where |
|---|---|
| Settings: ticket prefix, main branch, remote, protected paths, tmux session, format | `config`, `roles.tsv`, `ownership.tsv` (committed) |
| Tickets, handoffs, messages, per-session notes | `tickets/`, `handoffs/`, `worklog/` |
| Shared findings for every session | `notes.md` (`af note`) |
| One entry per turn (can miss or merge turns) | `conversations/<name>/<date>.md` |
| Session registry, provenance, daily report | `sessions.tsv` (committed, no machine paths), `af who`, `af report` |
| Each session's folder and transcript on this machine | `sessions.local.tsv` (gitignored) |
| Live state, inboxes, locks | `state/` (gitignored) |
| Raw transcripts | `~/.claude/projects/` and `~/.codex/sessions/`, copied to `claude-code-transcripts/` (gitignored) and `~/claude-archive/<repo>/` |

`af transcripts check` reconciles transcripts with the registry and commit trailers;
`af transcripts collect` copies them with a `MANIFEST.tsv` and runs the secret scan (it does not
commit). Extra folders whose sessions belong to the project go in `transcript-dirs.txt`, and the
dashboard's away threshold in `away-minutes`; both are this machine's only (gitignored).
