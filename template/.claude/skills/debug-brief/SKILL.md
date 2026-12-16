---
name: debug-brief
description: Write up a root-cause analysis as a fix brief on the bug ticket and hand it to the lead. Used by debug.
---
# Debug brief

Comment on the bug ticket (write the brief to a file with the Write tool, then `agentops/bin/ticket comment AF-NNN --file <path>`,
so it stays off the command line where the shell guard reads it), then message the ticket's lead
(`lead:` on the ticket; your banner's lead if it has none):
```
REPRO: <exact command>; fails <n>/<n> times
EVIDENCE: <log lines, file:line, test output path>
FAULT OR BUG: environment fault handled wrongly | product bug | environment
ROOT CAUSE: <one paragraph>
FIX: <proposed change, files>
OWNER: <area / original session from agentops/who-did-what.md>
REGRESSION TEST: <what would have caught it>
```
