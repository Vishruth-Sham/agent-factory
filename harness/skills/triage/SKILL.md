---
name: triage
description: Decide what happens to each new or untriaged bug — assign to the original owner (resuming its session), send to debug, hand to another lead, or wontfix with a reason. Leads only.
---
# Triage

For each untriaged bug that is yours or no lead's (`af ticket list --untriaged`; your
turn banner lists them):
1. Read it. Find who built the area: `agentops/who-did-what.md`, `git log` with the `Session:` trailer.
2. Decide:
   - **Clear cause and owner** → `af ticket assign AF-NNN <owner>`. If that session's
     context is still useful (small fix, recent), resume it: `af agent resume <owner>`, then
     message it the ticket. Otherwise start a fresh engineer on it. Link `caused-by AF-<original>`.
   - **Another lead's area** → `af ticket assign AF-NNN <their engineer or lead> --lead <them>`
     and message that lead. Their team fixes it.
   - **Cause unclear** → assign to `debug`; start it if needed (`af agent start debug`).
   - **Not worth fixing now** → `af ticket move AF-NNN wontfix --reason "…"`.
   - **Blocker** → move dependent tickets to `blocked`, tell the human.
3. One line per decision in WORKLOG.
