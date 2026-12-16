---
name: file-bug
description: File a bug ticket for a problem outside your own area, with repro and evidence, instead of fixing it yourself. Anyone. For a finding that isn't a bug, use agentops/bin/note add.
---
# File a bug

```bash
agentops/bin/ticket new --type bug --title "<symptom, not guess>" --component <area> \
  --priority <blocker|high|medium|low> --links "relates AF-<your ticket>" \
  --body-file <your scratchpad>/bug.md
```
Write `bug.md` first with the Write tool:
```
Found by <you> during AF-<your ticket>.
Repro: <exact command>
Expected: <…>
Actual: <…>
Evidence: <file:line, log or test-output path>
```
Long text goes in a file (`--body-file`, or `ticket comment AF-NNN --file <path>`), not on the command
line: the shell guard reads the whole command, heredocs included, and words like "reset --hard" or
"push" in a body make it ask the human.
The bug gets your lead (or you, if you are a lead); `--lead <name>` gives it to another lead.
Then `SendMessage` to that lead: "NEW BUG AF-NNN: <title>". If the area belongs to another lead's
team, your lead passes it on. Don't fix it: it's not your area. If it
blocks you, also move your own ticket to `blocked` and link it: `blocked-by AF-NNN`.
