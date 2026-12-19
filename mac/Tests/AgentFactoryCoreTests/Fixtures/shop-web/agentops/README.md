# The agent harness: how the team runs

If this file and a script disagree, the script is right: fix this file.

## Roles

Models, efforts and runtimes (Claude Code or Codex) are set only in `roles.tsv`. Role prompts are in `.claude/agents/`.

| Role | Default model · effort | Does | Folder |
|---|---|---|---|
| `lead`, `lead-<area>` | Opus · medium | Tickets, starts its engineers, reviews, merges its tickets, WORKLOG | main checkout |
| `cto` | Opus · high | Architecture and ADRs, when you call it | main checkout |
| `qa` | Opus · medium | Answers questions; may propose ADRs | main checkout |
| `eng-<area>` | Opus · medium; Sonnet · high for very small tickets | One ticket | `.worktrees/<name>`, branch `wt/<name>` |
| `ops` | Opus · medium | This tooling | own worktree |
| `debug` | Opus · medium | Root cause and fix brief | main checkout |
| `scrum-master` | Sonnet · medium | Matches waiting tickets to free engineers (lead's OK), chases blocked work, stand-up | main checkout |
| `reviewer` | Opus · high (subagent of the lead, skill `integrate`) | Reviews a handoff | n/a |

Add a role: a line in `roles.tsv` and a prompt in `.claude/agents/<role>.md`. Any role can have many
sessions: a session named `<role>-<anything>` gets that role (`lead-web`, `qa-2`), and
`eng-<anything>` gets `engineer`, unless you pass `--role`.

## Teams

Several leads can run at once, each with its own engineers:

```
lead-web ── eng-login, eng-cart, eng-search
lead-api ── eng-auth, eng-billing
```

- An engineer reports to the lead that started it (`agent start … --lead` to choose); it is in the
  registry, the dashboard's LEAD column and the engineer's banner. `status --team` shows the tree.
- Tickets carry `lead:` (`ticket new --lead`, `ticket assign … --lead`; default: the lead running
  the command). `ticket list --lead <name>` filters by it.
- Each lead's per-turn "needs your attention" block covers its own team and tickets, plus anything
  no lead owns. A lead lands only its own tickets, and real `land` runs take turns.
- Leads talk to each other with `SendMessage`; their banners list the other leads. `bin/msg`
  reaches any session, Claude or Codex (see "Codex sessions").
- **Scrum master** (`agent start scrum-master`, optional): `bin/assign status` lists waiting tickets
  and each team's free and busy engineers. It proposes a match to the ticket's lead, and after the
  lead's OK runs `ticket assign` and messages the engineer. It never starts sessions or lands.
- **Shared notes** (`bin/note add "…"`, `note list`, `note unread`; stored in `notes.md`): findings
  for everyone. Each session sees notes it hasn't read at its next turn. Information only: work
  moves through tickets and leads.

## Start, stop, watch

Say "resume", "shut down", "start the cto" or "status" to Claude (skill `team`), or run:

| Command (`agentops/bin/…`) | Effect |
|---|---|
| `agent start <name> --ticket AF-N [--lead L] [--runtime codex]` | New session in its own tmux window (`lead-web` starts another lead); `--runtime` overrides the role's runtime |
| `agent resume <name>` | Same conversation. Model and effort come from `roles.tsv`; engineers keep the ones they were started with |
| `agent up [--open]` | Resumes the lead, sessions with active tickets and sessions left open; `--open` opens iTerm (macOS) |
| `agent down --checkpoint` | Asks every live session to note where it stopped |
| `agent down` | Backs up transcripts, writes the report, detaches. Sessions keep running |
| `agent attach` | Attach to this repo's tmux session (`tmux_session` in `config`, default `agents`; iTerm: one tab per session) |
| `status [--watch] [--needs-me] [--team]` | Dashboard. MODEL is the model of the latest reply; effort is the launch value. `--team`: each lead and its engineers |

## Codex sessions

Any role can run on the OpenAI Codex CLI instead of Claude Code: set `runtime` to `codex` in its
`roles.tsv` row, or start one session that way (`agent start eng-3 --runtime codex`). Claude and
Codex sessions share one team: the same tickets, handoffs, notes, dashboard, guards and `land`.

| Claude Code | Codex | Where |
|---|---|---|
| `CLAUDE.md` → `CLAUDE.agent-factory.md` | the same rules, its role prompt and `codex.md` (the word mapping), given at launch as developer instructions; `AGENTS.md` points hand-started sessions to them | `bin/agent` |
| `.claude/settings.json` hooks | `.codex/hooks.json`: the same scripts on the same events, plus `PermissionRequest` | `.claude/hooks/` |
| Edit / Write guard | `apply_patch` guard (every file in the patch) | `guard_ownership.py` |
| `ask` before `land` and closing a ticket | Codex's own approval prompt from `.codex/rules/agent-factory.rules`; the shell guard refuses any other spelling | `guard_bash.py` |
| `permissions.deny` for `.env` | Codex reads files through the shell, where the shell guard refuses `.env` | `guard_bash.py` |
| `--model`, `--effort` | `-m` (`codex_model` in `config` when `roles.tsv` names a Claude model), `model_reasoning_effort` | `bin/agent` |
| skills in `.claude/skills/` | `.agents/skills` links to them | `install.py` |
| `SendMessage` | `bin/msg <name> "…"`: typed into the recipient's window, or kept for its next turn | `bin/msg` |
| `Notification` (waiting for you) | `PermissionRequest` | `session_events.py` |
| conversation log read from the transcript | the hooks write the turn down as it happens | `session_events.py` |
| transcripts in `~/.claude/projects/` | `~/.codex/sessions/`, backed up into `codex-sessions/` | `bin/transcripts` |

Sandbox and approvals come from `config` (`codex_sandbox`, `codex_approval`, `codex_network`). With
`workspace-write`, a worktree session may also write the main checkout (`--add-dir`), where tickets
and handoffs live.

**What Codex can't match**
- Codex loads `.codex/` (hooks and rules) only in a **trusted project**. Say yes when Codex asks
  whether to trust the repository (worktrees inherit it); `agent start` warns while it isn't.
  Without it a Codex session runs with no guards, banner, notes or messages.
- Codex runs a project's hooks only after you review them (`/hooks`), and again after every
  change. `codex_hook_trust = bypass` (the default) starts sessions with
  `--dangerously-bypass-hook-trust` so an upgrade can't silently switch the guards off; it skips
  that review for every enabled hook, yours included. Set `review` to trust them yourself.
- No hook can ask on Codex, so the two approval gates rely on the rules file matching the exact
  command. `land --dry-run` asks too (a prefix rule can't exempt it).
- `SendMessage` doesn't exist across Codex sessions. `bin/msg` types into the recipient's tmux
  window, which a Codex sandbox may not reach (macOS): the message then waits in the inbox until the
  recipient's next turn, and `msg` says so.
- Claude Code subagents (`reviewer`): a Codex lead spawns a Codex sub-agent and points it at
  `.claude/agents/reviewer.md`. There is no per-subagent model setting from `roles.tsv`.
- The dashboard's MODEL column is the model of the latest Codex turn; Codex has no `/effort`
  history, so effort is the launch value.

## From ticket to merge

1. `ticket new` (skill `write-ticket`): owned paths, acceptance criteria, verify command.
2. The lead starts the engineer (skill `spawn-engineer`).
3. Engineer: `in-progress`, commits with `Ticket:`, `Agent:`, `Session:` trailers.
4. Handoff in `handoffs/<name>/<TICKET>.md` (COMMIT, VERIFY, RESULT with counts), then `in-review`.
5. Lead (skill `integrate`): `bin/land <key> --dry-run` (tests at the handed-off commit, ownership,
   protected paths), then the `reviewer` subagent.
6. `bin/land <key>` asks you once (it closes the ticket), then pushes, opens and merges a PR with
   `gh`, updates main, closes the ticket (`done` needs the tests passing on main) and refreshes the
   records. Safe to rerun.

`ticket` sends no messages: `new` and `assign` only print a reminder. Each lead also gets a "needs
your attention" list (untriaged, blocked, stale, waiting for review) on every turn.

## What the guards do

| Guard | Refuses | Asks you |
|---|---|---|
| `guard_ownership.py` (Edit, Write, Codex `apply_patch`) | `.env` files, protected paths, direct ticket edits | nothing |
| `guard_bash.py` (shell) | commands touching `.env`, printing the environment, `git add -A`/`.`, `commit -a`, tests piped to `tail`/`head`, force push, shell writes to protected paths, commits with secrets or missing trailers, commits in a folder it can't tell | closing a ticket: a real `bin/land` run, `ticket move <key> done` / `ticket close <key>` (on Codex: Codex's prompt, see above) |

Sessions you start by hand have no trailer rule; the other shell rules still apply.

**Known gaps**
- A shell command that writes into `.claude/` or `agentops/` (a script, a redirect) is **not**
  caught: the ownership guard only sees Edit and Write. `land` checks the whole diff instead.
- The shell guard follows `git -C` and `cd`; when it can't tell the folder (`$VAR`), it refuses
  the commit. Git run from inside a script or an alias is not seen.
- Both guards match text. They stop accidents, not a determined session.

Other hooks: `session_events.py` (session registry, banner, dashboard state, conversation log,
transcript backup on exit) and `post_tool.py` (checks handoffs, logs sent messages). Hooks and
`ownership.tsv` are read from the **main checkout**, so a fix applies only once it is on main.

## Records

| What | Where |
|---|---|
| Settings: ticket prefix, main branch, remote, protected paths | `config` |
| Tickets, handoffs, messages, per-session notes | `tickets/`, `handoffs/`, `worklog/` |
| Shared findings for every session | `notes.md` (`bin/note`) |
| One entry per turn (can miss or merge turns) | `conversations/<name>/<date>.md` |
| Session registry, provenance, daily report | `sessions.tsv`, `bin/who`, `bin/report` |
| Raw transcripts | `~/.claude/projects/` and `~/.codex/sessions/`, copied to `claude-code-transcripts/` (gitignored) and `~/claude-archive/<repo>/` |

`bin/transcripts check` reconciles transcripts with the registry and commit trailers;
`bin/transcripts collect` copies them with a `MANIFEST.tsv` and runs the secret scan (it does not
commit). Extra folders whose sessions belong to the project go in `transcript-dirs.txt`.
