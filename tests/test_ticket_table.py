"""the ticket table under the dashboard's session table."""
import datetime as dt
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path

from support import BIN, HARNESS, HOOKS, LIB, ROOT

loader = SourceFileLoader("bin_status_table", str(BIN / "status"))
status = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(status)


def ago(minutes):
    return (dt.datetime.now().astimezone() - dt.timedelta(minutes=minutes)).isoformat(timespec="seconds")


def ticket(key, state, title="A title", body="## Description\n**Goal.** Do the `thing`.\n", updated=None):
    return {"key": key, "status": state, "title": title, "assignee": "ops", "_body": body,
            "updated": ago(1) if updated is None else updated, "type": "task"}


class TicketTable(unittest.TestCase):
    def test_open_ticket_shows_title_and_clean_description(self):
        text = "\n".join(status.ticket_table([ticket("AF-1", "in-progress")]))
        self.assertIn("A title", text)
        self.assertIn("Do the thing.", text)
        self.assertNotIn("**", text)

    def test_blocked_comes_before_todo(self):
        text = "\n".join(status.ticket_table([ticket("AF-1", "todo"), ticket("AF-2", "blocked")]))
        self.assertLess(text.index("AF-2"), text.index("AF-1"))

    def test_done_shows_for_ten_minutes_without_description(self):
        text = "\n".join(status.ticket_table([ticket("AF-1", "done", updated=ago(3)),
                                               ticket("AF-2", "done", updated=ago(11))]))
        self.assertIn("AF-1", text)
        self.assertNotIn("AF-2", text)
        self.assertNotIn("Do the thing", text)

    def test_untouched_todo_folds_into_one_line(self):
        lines = status.ticket_table([ticket("AF-1", "todo", updated=ago(2 * 24 * 60)),
                                     ticket("AF-2", "backlog", updated=ago(25 * 60)),
                                     ticket("AF-3", "todo", updated=ago(60))])
        self.assertIn("older todo (untouched a day): AF-1, AF-2", lines)
        self.assertEqual(sum("Do the thing" in line for line in lines), 1)

    def test_active_work_shows_however_old(self):
        old = ago(5 * 24 * 60)
        text = "\n".join(status.ticket_table([ticket(f"AF-{i}", s, updated=old)
                                               for i, s in enumerate(["in-progress", "in-review", "blocked"])]))
        self.assertNotIn("older todo", text)
        self.assertEqual(text.count("Do the thing"), 3)

    def test_long_lines_are_clipped_and_empty_description_skipped(self):
        lines = status.ticket_table([ticket("AF-1", "todo", title="x" * 300, body="## Description\n\n## Comments\n")])
        self.assertTrue(all(len(line) <= status.WIDTH for line in lines))
        self.assertEqual(len([line for line in lines if line]), 2)

    def test_needs_me_lists_only_waiting_sessions_longest_first(self):
        rows = [{"name": "lead", "session_id": "a", "state": "waiting for you", "since_min": 2, "last_action": "close AF-1?"},
                {"name": "cto", "session_id": "b", "state": "working", "since_min": 9},
                {"name": "eng-x", "session_id": "c", "state": "waiting for you", "since_min": 7}]
        text = status.needs_me(rows)
        self.assertNotIn("cto", text)
        self.assertIn("close AF-1?", text)
        self.assertLess(text.index("eng-x"), text.index("lead"))

    def test_needs_me_says_when_nobody_waits(self):
        self.assertIn("nobody is waiting on you", status.needs_me([]))

    def test_no_tickets_no_table(self):
        self.assertEqual(status.ticket_table([]), [])


if __name__ == "__main__":
    unittest.main()
