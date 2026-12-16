"""the codebase is open to every role except ops; the guard's own rules still apply."""
import json
import os
import subprocess
import sys
import unittest
from pathlib import Path

from support import ROOT
GUARD = ROOT / ".claude" / "hooks" / "guard_ownership.py"
ROLES = ("lead", "cto", "qa", "debug", "eng-api", "eng-web")
CODE = ("src/app/server.py", "tests/api/test_parser.py", "pyproject.toml", "Makefile",
        "scripts/verify", "docs/design/recovery.md", "README.md")


def decision(name, path):
    """What guard_ownership decides for a session editing a file, using this checkout's rules."""
    env = {**os.environ, "AGENT_NAME": name, "AGENT_ROLE": name, "AGENTOPS_MAIN": str(ROOT)}
    payload = json.dumps({"tool_input": {"file_path": str(ROOT / path)}, "cwd": str(ROOT)})
    r = subprocess.run([sys.executable, str(GUARD)], input=payload, capture_output=True, text=True,
                       env=env, check=True)
    return json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"] if r.stdout else "allow"


class Ownership(unittest.TestCase):
    def expect(self, want, names, paths):
        for name in names:
            for path in paths:
                self.assertEqual(decision(name, path), want, f"{name} {path}")

    def test_every_role_but_ops_edits_the_codebase(self):
        self.expect("allow", ROLES, CODE)

    def test_no_edit_asks(self):
        self.expect("allow", ["lead", "eng-api", "ops"],
                    [".claude/ownership.tsv", ".claude/hooks/guard_ownership.py",
                     "agentops/bin/land", "CLAUDE.md", "src/app/server.py"])

    def test_protected_paths_are_refused_to_everyone(self):
        self.expect("deny", ["lead", "ops", "eng-api"], ["vendor/lib.py", "vendor/deep/er/x.js"])

    def test_secrets_and_tickets_still_refused(self):
        self.expect("deny", ["lead", "eng-api"], [".env", "config/.env", "agentops/tickets/AF-001-x.md"])

    def test_env_example_is_allowed(self):
        self.expect("allow", ["eng-api"], [".env.example"])


if __name__ == "__main__":
    unittest.main()
