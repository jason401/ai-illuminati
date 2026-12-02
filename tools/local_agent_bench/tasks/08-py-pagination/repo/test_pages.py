import unittest
from pages import page, page_count


class PagesTest(unittest.TestCase):
    def test_count_exact(self):
        self.assertEqual(page_count(20, 10), 2)

    def test_count_partial(self):
        self.assertEqual(page_count(21, 10), 3)

    def test_count_empty(self):
        self.assertEqual(page_count(0, 10), 0)

    def test_first_page(self):
        self.assertEqual(page(list(range(25)), 1, 10), list(range(10)))

    def test_last_page(self):
        self.assertEqual(page(list(range(25)), 3, 10), [20, 21, 22, 23, 24])

    def test_bad_size(self):
        with self.assertRaises(ValueError):
            page_count(5, 0)


if __name__ == "__main__":
    unittest.main()
