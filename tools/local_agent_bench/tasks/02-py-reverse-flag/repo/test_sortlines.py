import io
import unittest
from sortlines import main, sort_lines


def run(argv, text):
    out = io.StringIO()
    main(argv, io.StringIO(text), out)
    return out.getvalue().splitlines()


class SortLinesTest(unittest.TestCase):
    def test_plain(self):
        self.assertEqual(run([], "b\na\nc\n"), ["a", "b", "c"])

    def test_unique(self):
        self.assertEqual(run(["--unique"], "b\na\nb\n"), ["a", "b"])

    def test_reverse(self):
        self.assertEqual(run(["--reverse"], "b\na\nc\n"), ["c", "b", "a"])

    def test_reverse_unique(self):
        self.assertEqual(run(["--reverse", "--unique"], "a\nb\na\n"), ["b", "a"])

    def test_function(self):
        self.assertEqual(sort_lines(["b", "a"], reverse=True), ["b", "a"])


if __name__ == "__main__":
    unittest.main()
