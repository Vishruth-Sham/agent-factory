"""af verify must not save credential values. Uses a fake token and a copy of verify."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from support import BIN, HARNESS, HOOKS, LIB, ROOT

VERIFY = BIN / "verify"
FAKE = "fake-token-for-test-1234567890"
CHILD = "import os; print(os.environ['APP_TOKEN']); print('Ran 1 test in 0.1s'); print('OK')"


class VerifyRedaction(unittest.TestCase):
    def test_token_reaches_neither_the_terminal_nor_the_saved_file(self):
        # Outside any git checkout, verify saves next to its own copy, not in the real test-output/.
        project = Path(tempfile.mkdtemp())
        (project / "scripts").mkdir()
        shutil.copy(VERIFY, project / "scripts" / "verify")
        r = subprocess.run([sys.executable, str(project / "scripts" / "verify"), "--", sys.executable, "-c", CHILD],
                           cwd=project, capture_output=True, text=True,
                           env={**os.environ, "APP_TOKEN": FAKE})
        saved = next((project / "test-output").iterdir()).read_text()
        self.assertIn("executed=1 passed=1", r.stdout)
        self.assertIn("[REDACTED]", saved)
        self.assertNotIn(FAKE, saved + r.stdout)

    def test_other_secret_names_are_redacted_too(self):
        project = Path(tempfile.mkdtemp())
        (project / "scripts").mkdir()
        shutil.copy(VERIFY, project / "scripts" / "verify")
        child = ("import os; print(os.environ['DB_PASSWORD'], os.environ['STRIPE_API_KEY']); "
                 "print('Ran 1 test in 0.1s'); print('OK')")
        admin = {"DB_PASSWORD": "fake-admin-login-0004", "STRIPE_API_KEY": "fake-admin-password-0005"}
        r = subprocess.run([sys.executable, str(project / "scripts" / "verify"), "--", sys.executable, "-c", child],
                           cwd=project, capture_output=True, text=True, env={**os.environ, **admin})
        saved = next((project / "test-output").iterdir()).read_text()
        for value in admin.values():
            self.assertNotIn(value, saved + r.stdout)


if __name__ == "__main__":
    unittest.main()
