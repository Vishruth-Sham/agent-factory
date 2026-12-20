---
name: explore
description: Research a topic on the web with a subagent and come back with sourced findings. Use when the human says "explore", "look into", "research", "what are the options for" or "find out how others do" something. For code searches in this repo use the Explore agent instead.
---
# Explore

Read-only research, done by a subagent so the web pages and search noise stay out of your context.

1. **Frame it.** Restate the question in one line and list 2–4 sub-questions. If it is too vague
   to search, ask one clarifying question, otherwise go.
2. **Delegate.** Start one `general-purpose` subagent (`Agent` tool) with `model: "opus"` (the
   latest Opus) and `effort: "medium"`, and a self-contained prompt:
   the question, the sub-questions, and these rules for it:
   - Run the sub-question searches in the same turn with `WebSearch`, mode "standard"; use
     "extended" only if results come back thin, off-target or outdated, or for niche or very recent facts.
   - Read a page in full only when an excerpt isn't enough or exact wording matters.
   - Prefer primary sources (docs, specs, source repos) over blog summaries; say where sources
     disagree; note dates.
   - Change no files. Put no credentials, ticket contents or `.env` data in a query.
   - Report in this shape, under 400 words: **Answer** (2–4 sentences); **Findings** (bullets, each
     with its source link); **Options / trade-offs** (only if a choice is asked for, ending with a
     recommendation); **Unsure** (what it could not confirm).
   For a broad question with clearly independent parts, start one subagent per part in the same turn, each with the same model and effort.
3. **Relay.** Pass the subagent's report to the human in that shape. Don't re-research; if a gap
   matters, send the same subagent a follow-up with `SendMessage`.
4. If the finding decides how something is built or run here, offer to record it
   (skill `agent-factory:record-decision`); don't record it unasked.
