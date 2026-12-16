---
name: spawn-engineer
description: Start an engineer session for a ticket in its own worktree, with the right model, ownership and kickoff message. Any lead; the engineer reports to the lead that starts it.
---
# Start an engineer

1. Check: the ticket exists, has acceptance criteria and a verify command; no other running
   engineer's ticket covers the same paths (nothing enforces this). There is no cap on
   how many engineers run at once. `agentops/bin/status` shows who's running.
2. Assign: `agentops/bin/ticket assign AF-NNN eng-<area>` (this also makes you the ticket's lead).
   Engineer names are shared by every team: check `agentops/bin/status --team` and pick a free one.
3. Pick the model for this ticket, one of two (the aliases mean the latest version):
   - **Opus medium** (default): `agentops/bin/agent start eng-<area> --ticket AF-NNN`
   - **Sonnet high**, for a very small ticket: add `--model sonnet --effort high`. Very small =
     about 30 changed lines or fewer outside tests, and nothing touching data writes, security,
     error handling or recovery, secrets, or the project's invariants (CLAUDE.md). In doubt, it is not very small. This is
     for implementing only: every review runs on Opus high (skill `integrate`).

   - **On Codex**, when the human asks for it or roles.tsv says `codex` for engineers: add
     `--runtime codex` (its model is `codex_model` in agentops/config unless you pass `--model`).

   Say which and why in the WORKLOG line. Resume keeps the choice. This creates
   `.worktrees/eng-<area>` on branch `wt/eng-<area>` and a tmux pane, and records you as its lead
   (its banner tells it to report to you). Another lead's ticket: `--lead <them>`, after asking them.
4. Kick off: `SendMessage` to `eng-<area>` (`agentops/bin/msg eng-<area> "…"` if either of you runs on
   Codex): "ASSIGNED AF-NNN: <title>. Read it with `agentops/bin/ticket show AF-NNN`, then start." Ask for an idle notice if offered, so you hear
   if it stops without a handoff.
5. Log one line in WORKLOG's agent map.
