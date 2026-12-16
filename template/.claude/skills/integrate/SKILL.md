---
name: integrate
description: Integrate a handoff into main — rerun its check at the handed-off commit, review, ownership diff, human approval, merge, full suite, records. Leads only, for their own tickets.
---
# Integrate a handoff

1. `agentops/bin/land AF-NNN --dry-run`: reruns the handoff's tests at its commit, compares the
   counts and checks every changed file is the engineer's. It fails → back to the engineer.
   It also refuses any change to a protected path (agentops/config), and another lead's ticket.
   A dry run never asks. Real runs take turns: if another lead is landing, `land` waits for it.
2. Read the handoff's ACCEPTANCE and KNOWN GAPS in `agentops/handoffs/<name>/AF-NNN.md`.
3. Review: run the `reviewer` subagent on ticket, branch and SHA. It always runs on Opus high,
   however small the change: don't pass a model or effort. Copy its findings to the ticket
   (write the findings to a file, then `agentops/bin/ticket comment AF-NNN --file <path>`). `changes needed` → move the ticket back to `in-progress` and message the engineer.
4. Milestone (a new integration, a data migration, recovery behaviour)? Run the project's
   integration or end-to-end checks yourself, or ask the human, before landing.
5. `agentops/bin/land AF-NNN` (asks the human once: it closes the ticket, and their yes is the approval to merge). It pushes, opens and merges the PR, updates
   main, reruns the tests there, closes the ticket and refreshes the records. Do not push, merge or
   close by hand. If it stops, fix what it names and run it again; "MERGED, but…" means fix forward
   or revert now.
6. Copy its summary line to WORKLOG, tell the human what landed and what's next, and release anyone
   blocked on this ticket: your engineers directly, another lead's engineers through their lead.
