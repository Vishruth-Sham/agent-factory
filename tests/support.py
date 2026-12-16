"""A throwaway repository with agent-factory installed, shared by every test in one run.

Tests run against an installed copy, not template/ itself: the hooks and scripts find their
project from their own location and from git, exactly as they do in a real install.
"""
import atexit
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

FACTORY = Path(__file__).resolve().parents[1]
_TMP = Path(tempfile.mkdtemp(prefix="agent-factory-test-"))
atexit.register(shutil.rmtree, _TMP, ignore_errors=True)
ROOT = _TMP / "project"
GIT = ["git", "-C", str(ROOT), "-c", "user.name=t", "-c", "user.email=t@example.invalid"]

subprocess.run(["git", "init", "-q", "-b", "main", str(ROOT)], check=True)
subprocess.run([sys.executable, str(FACTORY / "install.py"), str(ROOT), "--protected", "vendor/*"],
               check=True, capture_output=True)
subprocess.run([*GIT, "add", "--", "."], check=True)
subprocess.run([*GIT, "commit", "-q", "-m", "install agent-factory"], check=True)
