import unittest
from settings import jobs


class SettingsTest(unittest.TestCase):
    def test_upload(self):
        self.assertEqual(jobs()["upload"]["retry"], {"delay": 30, "max_retries": 4})
        self.assertEqual(jobs()["upload"]["timeout"], 120)

    def test_others_unchanged(self):
        for name in ("download", "cleanup"):
            self.assertEqual(jobs()[name]["retry"], {"delay": 5, "max_retries": 3})


if __name__ == "__main__":
    unittest.main()
