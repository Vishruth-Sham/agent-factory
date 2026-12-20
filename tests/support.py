"""A throwaway agent-factory home and a repo set up for it, shared by every test in one run.

Tests run against an installed copy, not harness/ itself: install.py puts the harness in a temp home
(~/.agent-factory in real use) and `af init` sets the repo up, exactly as for a real team. The repo
holds no code; the hooks and commands find it from the folder they run in (or AGENTOPS_MAIN).
"""
import atexit
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

FACTORY = Path(__file__).resolve().parents[1]
_TMP = Path(tempfile.mkdtemp(prefix="agent-factory-test-"))
atexit.register(shutil.rmtree, _TMP, ignore_errors=True)
HOME = _TMP / "af-home"
HARNESS = HOME / "current"
BIN = HARNESS / "bin"
HOOKS = HARNESS / "hooks"
LIB = HARNESS / "lib"
ROOT = _TMP / "project"
GIT = ["git", "-C", str(ROOT), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]

subprocess.run([sys.executable, str(FACTORY / "install.py"), "--home", str(HOME), "--quiet"],
               check=True, capture_output=True)
subprocess.run(["git", "init", "-q", "-b", "main", str(ROOT)], check=True)
subprocess.run([sys.executable, str(BIN / "init"), str(ROOT), "--protected", "vendor/*"],
               check=True, capture_output=True)
subprocess.run([*GIT, "add", "--", "."], check=True)
subprocess.run([*GIT, "commit", "-q", "-m", "set up agent-factory"], check=True)
os.environ.setdefault("AF_HOME", str(HARNESS))
