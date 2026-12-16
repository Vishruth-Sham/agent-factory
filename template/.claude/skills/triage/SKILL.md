---
name: triage
description: Decide what happens to each new or untriaged bug — assign to the original owner (resuming its session), send to debug, or wontfix with a reason. Lead only.
---
# Triage

For each untriaged bug (`agentops/bin/ticket list --untriaged`; your turn banner lists them):
1. Read it. Find who built the area: `agentops/who-did-what.md`, `git log` with the `Session:` trailer.
2. Decide:
   - **Clear cause and owner** → `agentops/bin/ticket assign AF-NNN <owner>`. If that session's
     context is still useful (small fix, recent), resume it: `agentops/bin/agent resume <owner>`, then
     message it the ticket. Otherwise start a fresh engineer on it. Link `caused-by AF-<original>`.
   - **Cause unclear** → assign to `debug`; start it if needed (`agentops/bin/agent start debug`).
   - **Not worth fixing now** → `agentops/bin/ticket move AF-NNN wontfix --reason "…"`.
   - **Blocker** → move dependent tickets to `blocked`, tell the human.
3. One line per decision in WORKLOG.
