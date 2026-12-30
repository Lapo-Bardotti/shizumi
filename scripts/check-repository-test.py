#!/usr/bin/env python3
"""Tests of the rules on commit messages and pull requests in check-repository.py."""
import importlib.util
import os
import unittest

path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check-repository.py")
module = importlib.util.spec_from_file_location("check_repository", path)
check = importlib.util.module_from_spec(module)
module.loader.exec_module(check)

BODY = "## What changes\r\n\r\nA\r\n\r\n## Why\r\n\r\nB\r\n\r\n## How it was checked\r\n\r\nC\r\n\r\n## Checklist\r\n\r\n- [x] D"


class Messages(unittest.TestCase):
    def test_accepts(self):
        for message in ("fix(portal): keep the session\n\nIt was lost after a restart.", "docs: fix a link",
                        "feat!: drop macOS 25 (#12)\n\nThe app needs 26.", "Merge branch 'main'", "fixup! fix: a"):
            self.assertEqual(list(check.check_shape(message)), [], message)

    def test_refuses(self):
        for message in ("Update files", "feat(portal): add a page", "docs: " + "a" * 70, "docs: a\nb"):
            self.assertEqual(len(list(check.check_shape(message))), 1, message)


class PullRequests(unittest.TestCase):
    def problems(self, title="feat(portal): add a page", body=BODY, subjects=()):
        return len(list(check.check_pull_request(title, body, subjects)))

    def test_accepts(self):
        self.assertEqual(self.problems(subjects=["fix(portal): a", "docs(app): b", "fix: c"]), 0)
        self.assertEqual(self.problems(title="feat: add a page", subjects=["fix(app): a"]), 0)

    def test_refuses(self):
        self.assertEqual(self.problems(title="Add a page"), 1)
        self.assertEqual(self.problems(body=""), 4)
        self.assertEqual(self.problems(body=BODY.replace("B", "<!-- a hint -->")), 1)
        self.assertEqual(self.problems(subjects=["fix(app): a"]), 1)

    def test_refuses_a_session_link(self):
        link = "https://claude.ai/" + "code/session_1"
        self.assertEqual(len(list(check.check_text("message", link, None, True))), 1)


if __name__ == "__main__":
    unittest.main()
