---
name: team
description: Start, resume, stop or check the whole agent team (leads, engineers, scrum master, qa, cto, ops, debug) in tmux/iTerm. Use when the human says things like "resume", "resume the team", "start everyone", "good morning", "bring everyone back", "shut down", "good night", "stop for the day", "start the cto/qa/ops", "open the team", "who's doing what", "status", or types /team.
---
# Team control

The human talks to you; you run the commands. Run them from the project root. Never ask the human to
type a command you can run yourself. After each action, answer in two or three lines: who is
running, what is waiting for them, and anything stuck (from `af status`).

## "Resume" / "start everyone" / "good morning" (also plain `/team`)
```
af agent up --open
af status
```
Report only what `status` shows: never say a session is running unless it is listed there. If
`up` printed an error, quote it. `up` brings back the leads, everyone with an in-progress or blocked ticket, and every session that
was still open when things stopped (reboot, crash). Sessions the human closed themselves stay
closed. `--open` opens iTerm with one tab per session. If iTerm can't be opened, say:
"run `af agent attach` in iTerm".
Then show `af ticket board` in one line per column that isn't empty.

## "Start another lead" / "a second team"
`af agent start lead-<area>` (e.g. `lead-web`, `lead-billing`), then `af agent open`.
Any number of leads can run; each starts and lands its own engineers' tickets, and they message each
other to coordinate. Give it its first task in its own window. `af status --team` shows the teams.

## "Start the scrum master" / "start the assigner"
`af agent start scrum-master`, then `af agent open`. It matches waiting tickets
to free engineers after each lead's OK, chases blocked work, and gives the stand-up. One is enough
for every team.

## "Start <role>" (qa, cto, ops, debug, lead, scrum-master)
```
af agent start <role>
af agent open
```
If that role ran before and the human wants to continue it ("resume qa", "the cto from yesterday"),
use `af agent resume <role>` instead. If they didn't say, ask: fresh or continue?
CTO runs on Opus: start it, but remind them to close it when the planning is done.
Engineers are started by a lead (skill `agent-factory:spawn-engineer`), not here. If the human insists:
`af agent start eng-<area> --role engineer --ticket AF-NNN`.

## "Shut down" / "good night" / "stop for the day"
1. `af agent down --checkpoint` — every live session writes where it stopped on its ticket.
2. Wait until `af status` shows no session `working` (check every ~30 s, at most 5 min;
   tell the human which ones are still busy if it takes longer).
3. `af agent down` — backs up transcripts, writes today's report, detaches.
Sessions keep running idle (no usage). Say: "everything saved; say *resume* tomorrow".
If the human wants them **ended** (e.g. before a reboot): confirm first, then
`tmux kill-session -t =<tmux_session from agentops/config>` (the `=` makes tmux match that name exactly). `resume` brings them all back with their conversations.

## "Status" / "who's doing what"
`af status`, `af status --team` and `af ticket board`. Summarise;
don't paste the whole table.

## "Open it" / "I can't see it"
`af agent open`. If it says it is already open: "it's in another iTerm window (⌘` to cycle)".
