import unittest
from app import greet, report, users


class AppTest(unittest.TestCase):
    def test_load_user(self):
        self.assertEqual(users.load_user(1), "ada")

    def test_old_name_gone(self):
        self.assertFalse(hasattr(users, "fetch_user"))

    def test_greeting(self):
        self.assertEqual(greet.greeting(2), "hello grace")

    def test_report(self):
        self.assertEqual(report.report([1, 3]), ["ada", "?"])


if __name__ == "__main__":
    unittest.main()
