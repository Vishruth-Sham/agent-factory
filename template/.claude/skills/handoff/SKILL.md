---
name: handoff
description: Finish a ticket — commit by path with trailers, run the verify command, write the handoff file and send it to your lead. Used by engineers and ops.
---
# Hand off

1. Commit by path with trailers (from your banner):
   ```
   git add <path> <path>…
   git commit -m "<what changed>" -m "Ticket: AF-NNN
   Agent: <your name>
   Session: <your session id>"
   ```
2. Run the ticket's verify command through `scripts/verify`; keep the `VERIFY RESULT:` line exactly.
   If it isn't green, you're not done.
3. Write the handoff **in the main checkout** (path in your banner:
   `$AGENTOPS_MAIN/agentops/handoffs/<your name>/AF-NNN.md`), not in your worktree — tickets and
   handoffs are shared state that the lead and the ticket script read from the main checkout:
   ```
   TICKET: AF-NNN          BRANCH: <git branch>
   COMMIT: <git rev-parse HEAD — all 40 characters>
   ACCEPTANCE: <each criterion: met / not met, with evidence>
   VERIFY: <exact command, from the repo root>
   RESULT: <the VERIFY RESULT line, unchanged>
   CONTRACT CHANGES: none | <file + change>
   KNOWN GAPS: none | <list>
   ```
   A hook checks it. Don't commit it: your lead commits shared agentops/ state at integration.
4. `agentops/bin/ticket move AF-NNN in-review`.
5. `SendMessage` to your lead (named in your banner): "HANDOFF AF-NNN at <sha10>. VERIFY: <cmd>.
   RESULT: <line>." If someone is blocked on you, tell them too, but only a lead releases the dependency.
