---
name: file-bug
description: File a bug ticket for a problem outside your own area, with repro and evidence, instead of fixing it yourself. Anyone.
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
Then `SendMessage` to `lead`: "NEW BUG AF-NNN: <title>". Don't fix it: it's not your area. If it
blocks you, also move your own ticket to `blocked` and link it: `blocked-by AF-NNN`.
