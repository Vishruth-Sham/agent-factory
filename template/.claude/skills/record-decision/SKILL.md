---
name: record-decision
description: Record an architecture or design decision as an ADR and point the code at it. Used by the CTO, the lead and QA (QA writes them as proposed).
---
# Record a decision

Write `docs/decisions/ADR-NNN-<slug>.md` (next free number):
```
# ADR-NNN: <decision in one line>
Date: <YYYY-MM-DD>   Status: accepted | superseded by ADR-MMM   Decided by: <session> with <human>
## Context        what forced the decision; facts verified (and how)
## Options        each with its cost
## Decision       what we do
## Consequences   what gets easier, harder, what must be verified, which tickets follow
```
Status is `proposed` unless the human decided it in this session; QA always writes `proposed`, and
the lead or CTO changes it to `accepted` (with the date) when it is agreed.

Then (lead or CTO): link it from `docs/architecture.md`, and make sure the code it governs carries
`# Decision: … (ADR-NNN)` beside the relevant lines (ticket for the owner if not).
