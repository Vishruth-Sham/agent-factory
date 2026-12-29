"""Reading a Claude Code screen captured from tmux: the approval prompt, and the input line.

Shared by `af answer` (which presses a prompt's option), `af msg` and `af agent down --checkpoint`
(which must never type into a pane that shows a prompt: Enter would answer it).
"""
from __future__ import annotations

import hashlib
import re

# Decision: read the prompt from the screen, not from the state file. The state says *that* the
# agent waits (Notification, guard ask) but not which options Claude Code offers this time: their
# count and order change with the tool and the version (Bash: Yes / Yes, and always allow … /
# Yes, and switch to auto mode / No; Edit: Yes / Yes, and accept edits / No). Captured on Claude
# Code 2.1.346; tests/fixtures/claude-prompts holds those screens.
OPTION = re.compile(r"^\s*(?:❯\s*)?(\d{1,2})\.\s+(\S.*?)\s*$")
RULE = re.compile(r"^\s*─{8,}\s*$")      # the full-width rule above the prompt box
DASHES = re.compile(r"^\s*╌{8,}\s*$")    # the dashed box around the command or diff
MAX_FOOTER = 3                            # non-blank lines allowed below the options (key hints)
INPUT = re.compile(r"^\s*[❯>]\s?(.*)$")   # Claude Code's input line, between two rules


def norm(text: str) -> str:
    return " ".join(str(text).split()).casefold()


def digest(text: str) -> str:
    """A short fingerprint of a prompt's whole text, whitespace-insensitive: what the Mac app passes
    back with --expect-digest, so every line counts, not only the first."""
    return hashlib.sha256(norm(text).encode()).hexdigest()[:16]


def parse_prompt(screen: str) -> dict | None:
    """The approval prompt at the bottom of a captured screen, or None.

    {"question", "title", "detail": [lines], "options": [(number, text)], "text", "complete",
    "problem"}. The prompt must be the last thing on screen: the options run to the end bar a
    couple of key-hint lines, so a prompt already answered (scrolled up, followed by output) does
    not count. `complete` is False when the box can't be read whole: its top border is off screen,
    or there are more than two dashed lines (a command can hold a dashed line of its own and end
    the box early, hiding the rest of the command). Such a prompt still counts as a prompt (nothing
    may be typed into it), but must not be approved from outside the terminal.
    """
    lines = [l.rstrip() for l in screen.splitlines()]
    while lines and not lines[-1].strip():
        lines.pop()
    first = None
    for i in range(len(lines) - 1, -1, -1):
        m = OPTION.match(lines[i])
        if m and m.group(1) == "1":
            first = i
            break
    if first is None:
        return None
    options: list[list] = []
    i = first
    while i < len(lines):
        m = OPTION.match(lines[i])
        if m and int(m.group(1)) == len(options) + 1:
            options.append([int(m.group(1)), m.group(2)])
        elif options and lines[i].startswith("     ") and lines[i].strip():
            options[-1][1] += " " + lines[i].strip()  # a long option wrapped onto the next line
        else:
            break
        i += 1
    footer = [l for l in lines[i:] if l.strip()]
    if len(options) < 2 or len(footer) > MAX_FOOTER:
        return None
    q = first - 1
    while q >= 0 and not lines[q].strip():
        q -= 1
    if q < 0 or not lines[q].strip().endswith("?"):
        return None
    question = lines[q].strip()
    top = q - 1
    while top >= 0 and not RULE.match(lines[top]):
        top -= 1
    body = lines[top + 1:q]
    title = next((l.strip() for l in body if l.strip() and not DASHES.match(l)), "")
    dashed = [n for n, l in enumerate(body) if DASHES.match(l)]
    problem = ""
    if top < 0:
        problem = "the top of the prompt is off screen (it is taller than the pane)"
    elif len(dashed) > 2:
        problem = "the prompt has more than two dashed lines, so the command can't be read whole"
    if len(dashed) >= 2:
        # Everything between the first and the last dashed line: a dashed line inside the command
        # must not hide what follows it.
        detail = [l.strip() for l in body[dashed[0] + 1:dashed[-1]] if l.strip() and not DASHES.match(l)]
    else:
        rest = [l.strip() for l in body if l.strip() and not DASHES.match(l)]
        detail = rest[1:]
    text = "\n".join([*body, question])
    return {"question": question, "title": title, "detail": detail,
            "options": [(n, t) for n, t in options], "text": text,
            "digest": digest(text), "complete": not problem, "problem": problem}


# In a worktree the answer goes on: "Yes, I trust this folder and its repository".
TRUST = re.compile(r"^\s*(?:❯\s*)?(?:\d\.\s+)?Yes, I trust this folder\b")
TRUST_NO = re.compile(r"^\s*(?:❯\s*)?(?:\d\.\s+)?No, exit\s*$")


def asks_trust(screen: str) -> bool:
    """Claude Code's first question in a folder it has not run in: "do you trust this folder?".

    It comes before the session exists (no hook has run, so no registry row and no state), and its
    highlighted answer is "No, exit": an Enter typed here closes the agent."""
    # Decision: report it, never answer it. Rejected: pressing "Yes" for the human, or marking the
    # folder trusted in Claude Code's own settings: that question is Claude Code asking the person.
    last = [l for l in screen.splitlines() if l.strip()][-(3 + MAX_FOOTER):]
    return any(TRUST.match(l) for l in last) and any(TRUST_NO.match(l) for l in last)


def draft(screen: str) -> str:
    """Text already typed into Claude Code's input line (between its two rules), or ''.

    A message pasted now would be sent together with that half-written draft."""
    lines = [l.rstrip() for l in screen.splitlines()]
    rules = [n for n, l in enumerate(lines) if RULE.match(l)]
    for upper, lower in zip(rules[-2:-1], rules[-1:]):
        box = [l for l in lines[upper + 1:lower] if l.strip()]
        if not box:
            return ""
        m = INPUT.match(box[0])
        if not m or OPTION.match(box[0]):
            return ""
        typed = " ".join([m.group(1).strip(), *(l.strip() for l in box[1:])]).strip()
        return typed
    return ""


def summary(prompt: dict) -> str:
    """The first line of what is asked about: the command or file."""
    return prompt["detail"][0] if prompt["detail"] else (prompt["title"] or prompt["question"])
