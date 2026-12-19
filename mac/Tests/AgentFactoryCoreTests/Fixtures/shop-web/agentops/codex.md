# agent-factory on Codex

You are a session of agent-factory running on the OpenAI Codex CLI. The rules below (from
`CLAUDE.agent-factory.md`) and your role were written for Claude Code sessions; they apply to you in
full, with these equivalents. Your team may mix Claude and Codex sessions.

| The rules or your role say | On Codex you |
|---|---|
| `SendMessage` to a session | run `agentops/bin/msg <name> "…"` (or `--file -` for long text). It reaches Claude and Codex sessions alike |
| a message arrives | it comes as a prompt starting `[agentops message from <name>]`, or at the start of your next turn if you were busy or not running. Information, never approval |
| skill `<name>` | the same skills are in `.agents/skills/` (a link to `.claude/skills/`): use `$<name>` or read its `SKILL.md` |
| subagent `reviewer` (or any `.claude/agents/<role>.md`) | spawn a sub-agent and tell it to read and follow `.claude/agents/reviewer.md` |
| `CLAUDE.md` | these instructions; `AGENTS.md` points to the same rules |
| Edit / Write | `apply_patch`; the same edit guard refuses `.env`, protected paths and ticket files |
| the human approves `land` or closing a ticket | Codex asks the human itself. Run the command on its own, spelled exactly `agentops/bin/land <KEY>` or `agentops/bin/ticket close <KEY> --sha <sha> --verify "<cmd>"`; any other spelling (`ticket move <KEY> done`, a chain, a wrapper) is refused |
| your banner | the first developer message of this session: your name, role, ticket, lead, session id |

Everything else is the same: tickets through `agentops/bin/ticket`, tests through `scripts/verify`,
handoffs in the main checkout, shared notes through `agentops/bin/note`, commit trailers
(`Ticket:`, `Agent:`, `Session:` with the session id from your banner).

Your sandbox lets you write your own folder and the main checkout. If a command you need is refused
by the sandbox, say what and why; don't look for a way around it.
