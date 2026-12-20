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
- `af answer <name> approve|deny [--expect TEXT | --expect-digest D]` answers a Claude Code
  approval prompt from outside the terminal (the Mac app's Approve / Deny buttons). Only the human:
  it refuses when run from an agent session (AGENT_NAME, an agent's tmux pane, or a claude/codex
  process above it), and needs a terminal or the Mac app's token (`~/.agent-factory/human-token`,
  which the guards keep agents from reading). It reads the prompt from the agent's pane in this
  repo's tmux session, presses the one-time "Yes" or the "No" by number, and refuses, sending
  nothing, when no such prompt is on screen. Approve is also refused when the prompt can't be read
  whole (its top is off screen, or a dashed line inside the command could hide the rest), when it
  shows no command, or when it differs from the command the shell guard recorded when it asked.
  `--show` prints the prompt and its digest.
- `af msg` and `af agent down --checkpoint` look at the recipient's screen first: when it shows an
  approval prompt or a half-typed draft, the message waits in the inbox instead of being typed
  (Enter would answer the prompt). Messages from the human arrive as instructions; messages from
  other sessions as information.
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
| `guard_ownership.py` (Edit, Write; Read, Grep, Glob for secrets) | every `.env*` but `.env.example` and the human token (also reads), anything under `~/.agent-factory`, protected paths, the team's settings and state (`config`, `ownership.tsv`, `roles.tsv`, `sessions*.tsv`, `state/`; the ops role may edit the settings), direct ticket edits. Paths inside `.worktrees/<name>/` get the same rules | nothing |
| `guard_bash.py` (shell) | commands touching `.env*` or the human token, printing the environment, setting or unsetting `AGENT_*`/`AGENTOPS_*`/`TMUX_PANE` or `env -i`, `af answer`, tmux beyond reading (`send-keys`, `paste-buffer`, new windows …), `git add -A`/`.`/`./`, `commit -a`, tests piped to `tail`/`head`, force push, deleting main on the remote, shell writes to protected paths, team settings or `~/.agent-factory`, commits with secrets or missing trailers, commits in a folder it can't tell | closing a ticket: a real `af land` run, `af ticket move <key> done` / `af ticket close <key>`, in any wrapper, nested shell (`bash -c`, `eval`), variable or one-liner. Putting commits on main another way: `git push` to main, `git merge` on main, `gh pr merge`. It also refuses running an `af` that is not agent-factory's (a file of that name in the repo) |

Sessions you start by hand have no trailer rule; the other shell rules still apply.

**Known gaps**
- Both guards read the command text. A script that writes files or runs commands from inside is
  not seen; `land` checks the whole diff instead. They stop accidents and the spellings above, not
  a determined session on the same machine.
- Turn on GitHub branch protection for main with a required review: it is the one control an agent
  on your machine cannot edit.
- How much the gates matter depends on Claude Code's own permission mode. `af agent` passes no
  `--permission-mode`, so your default applies; with a broad Bash allow list the guards above are
  what stands between an agent and your repo.

Other hooks: `session_events.py` (session registry, banner, dashboard state, conversation log,
transcript backup on exit, rules for subagents) and `post_tool.py` (checks handoffs, logs sent
messages). They do nothing in a repo that isn't set up (no `agentops/config`). `ownership.tsv` and
`config` are read from the repo's **main checkout**; `land` reads them from the committed main
(the remote's, else local), so a settings change applies once it is committed there.

`land` runs the ticket's `verify:` command (set by the lead with `ticket new --verify`) and refuses
when the handoff's test command differs. Before pushing it checks that local main is ahead only by
records under `agentops/` and that `agentops/conversations/` holds no secret (`af secret-scan`
looks for `.env*` values and common key formats). A commit already on main is closed only when a
land merge of that ticket holds it.

## Records

| What | Where |
|---|---|
| Settings: ticket prefix, main branch, remote, protected paths, tmux session, format | `config`, `roles.tsv`, `ownership.tsv` (committed) |
| Tickets, handoffs, messages, per-session notes | `tickets/`, `handoffs/`, `worklog/` |
| Shared findings for every session | `notes.md` (`af note`) |
| One entry per turn (can miss or merge turns): full prompts and replies, **committed and pushed by land** | `conversations/<name>/<date>.md` |
| Session registry, provenance, daily report | `sessions.tsv` (committed, no machine paths), `af who`, `af report` |
| Each session's folder and transcript on this machine | `sessions.local.tsv` (gitignored) |
| Live state, inboxes, locks | `state/` (gitignored) |
| Raw transcripts | `~/.claude/projects/` and `~/.codex/sessions/`, copied to `claude-code-transcripts/` (gitignored) and `~/claude-archive/<repo>-<hash>/` (outside the repo, kept when you uninstall) |

`af transcripts check` reconciles transcripts with the registry and commit trailers;
`af transcripts collect` copies them with a `MANIFEST.tsv` and runs the secret scan (it does not
commit). Extra folders whose sessions belong to the project go in `transcript-dirs.txt`, and the
dashboard's away threshold in `away-minutes`; both are this machine's only (gitignored).

## Uninstall

Quit the Mac app and drag it from /Applications to the Trash. Remove agent-factory with
`rm -rf ~/.agent-factory` (and any `af` link you made with `--link-bin`). A repo keeps its records
in `agentops/`; delete that folder too if you no longer want them. Transcript copies stay in
`~/claude-archive/` until you delete them.
