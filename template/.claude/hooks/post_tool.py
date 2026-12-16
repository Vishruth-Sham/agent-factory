#!/usr/bin/env python3
"""PostToolUse hooks.

check_handoff   (Write|Edit on agentops/handoffs/**) the handoff has TICKET, COMMIT (a real
                commit), VERIFY and RESULT with counts; otherwise Claude is told what's missing.
log_message     (SendMessage) appends the message, with time, sender and recipient, to
                agentops/worklog/<sender>.md, so every message between sessions is on file.
"""
import json
import os
import re
import sys
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[2]  # the main checkout: hooks run from there (see run)
sys.path.insert(0, str(PROJECT / "agentops" / "lib"))
import agentops_common as c  # noqa: E402


def block(reason: str) -> None:
    print(json.dumps({"decision": "block", "reason": reason}))
    sys.exit(0)


def check_handoff(data: dict) -> None:
    ti = data.get("tool_input") or {}
    path = Path(ti.get("file_path", ""))
    if "agentops/handoffs/" not in str(path) or path.suffix != ".md":
        return
    try:
        text = path.read_text()
    except OSError:
        return
    problems = c.handoff_problems(text, cwd=data.get("cwd") or None)
    if problems:
        block(f"Handoff {path.name} is incomplete — fix it before sending:\n- " + "\n- ".join(problems))


def log_message(data: dict) -> None:
    ti = data.get("tool_input") or {}
    ident = c.identity()
    sender = ident["name"] or f"human-{data.get('session_id', '')[:8]}"
    to = ti.get("to") or ti.get("recipient") or ti.get("target") or "?"
    text = ti.get("message") or ti.get("content") or ti.get("text")
    if text is None:
        text = json.dumps(ti)
    resp = data.get("tool_response")
    if isinstance(resp, str):
        try:
            resp = json.loads(resp)
        except json.JSONDecodeError:
            pass
    status, msg_id = "", ""
    if isinstance(resp, dict):
        msg_id = resp.get("msg_id", "")
        if resp.get("success") is False:
            status = " · NOT DELIVERED"
    elif isinstance(resp, str) and re.match(r"\s*not (sent|delivered)", resp, re.I):
        status = " · NOT DELIVERED"
    log = c.agentops_dir() / "worklog" / f"{sender}.md"
    log.parent.mkdir(parents=True, exist_ok=True)
    with c.Lock("worklog"):
        with log.open("a") as f:
            f.write(f"\n### {c.now()} · {sender} → {to}{status}{' · msg ' + msg_id[:8] if msg_id else ''}\n\n{str(text).strip()}\n")


def main() -> None:
    which = sys.argv[1] if len(sys.argv) > 1 else ""
    data = json.load(sys.stdin)
    if which == "check_handoff":
        check_handoff(data)
    elif which == "log_message":
        log_message(data)


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as e:
        print(f"agentops post-tool hook error: {e}", file=sys.stderr)
        sys.exit(0)
