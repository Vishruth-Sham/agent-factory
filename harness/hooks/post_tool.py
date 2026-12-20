#!/usr/bin/env python3
"""PostToolUse hooks.

check_handoff   (Write|Edit, or Codex's apply_patch, on agentops/handoffs/**) the handoff has TICKET,
                COMMIT (a real commit), VERIFY and RESULT with counts; otherwise the session is told
                what's missing.
log_message     (SendMessage) appends the message, with time, sender and recipient, to
                agentops/worklog/<sender>.md, so every message between sessions is on file.
"""
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))  # this agent-factory version
import agentops_common as c  # noqa: E402


def block(reason: str) -> None:
    print(json.dumps({"decision": "block", "reason": reason}))
    sys.exit(0)


def check_handoff(data: dict) -> None:
    cwd = data.get("cwd") or os.getcwd()
    for raw in c.edited_paths(data.get("tool_name", ""), data.get("tool_input") or {}):
        path = Path(raw) if Path(raw).is_absolute() else Path(cwd) / raw
        if "agentops/handoffs/" not in str(path) or path.suffix != ".md":
            continue
        try:
            text = path.read_text()
        except OSError:
            continue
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
    c.log_message(sender, to, str(text), status, msg_id)


def main() -> None:
    which = sys.argv[1] if len(sys.argv) > 1 else ""
    data = json.load(sys.stdin)
    if data.get("cwd") and os.path.isdir(data["cwd"]):
        os.chdir(data["cwd"])  # the repo is found from the session's folder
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
