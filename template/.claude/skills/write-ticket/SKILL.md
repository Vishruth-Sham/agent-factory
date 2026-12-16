---
name: write-ticket
description: Turn a design decision, ADR or contract into a well-formed ticket with owned paths, links, acceptance criteria and a verify command. Used by the lead and the CTO.
---
# Write a ticket

1. One ticket = one area, one owner, one handoff. Split anything bigger.
2. Create it:
   ```bash
   agentops/bin/ticket new --type task --title "<imperative title>" --epic AF-<epic> \
     --component <area> --priority <p> --verify "scripts/verify --name <area> -- <test command>" \
     --body-file <your scratchpad>/ticket.md
   ```
   Write the description to that file first with the Write tool: on the command line (even in a
   heredoc) the shell guard reads it, and gate words in it make it ask the human.
   The description must contain:
   - **Goal**: one paragraph, in terms of the project's spec or the user's ask.
   - **Owned paths**: globs. They say where the engineer works; product code needs no `.claude/ownership.tsv` rows.
   - **Contracts used**: files in `docs/contracts/`.
   - **Acceptance criteria**: numbered, each machine-checkable (a test name, a command and its expected output).
   - **Out of scope**.
3. Dependencies: `agentops/bin/ticket link <key> blocked-by <other>`.
4. Epics follow the project's milestones (e.g. Setup, MVP, Hardening, Release): `ticket new --type epic`.
