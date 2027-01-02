"""An answer that takes keyboard focus (⌘⇧R reply) must not draw the system's blue focus ring: after a click on a
picture inside it, the ring stayed around the whole answer. The brief reply-jump highlight is a separate background
that the chat clears by itself (ChatFind.locate)."""
import pathlib, re, unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCE = (ROOT / 'app/modules/AIChat/ReplyViews.swift').read_text()


class ReplyFocusRing(unittest.TestCase):
    def test_focusable_answer_hides_the_ring(self):
        self.assertIn('.focusable().quietFocus().focused($focused)', SOURCE)
        self.assertRegex(SOURCE, r'func quietFocus\(\)[^}]*focusEffectDisabled\(\)')

    def test_no_bare_focusable_left(self):
        self.assertEqual(re.findall(r'\.focusable\(\)(?!\.quietFocus)', SOURCE), [])

    def test_reply_jump_highlight_still_clears(self):
        find = (ROOT / 'app/modules/AIChat/ChatFind.swift').read_text()
        self.assertIn('navigation.replyTarget = nil', find.split('func locate')[1].split('func chooseReply')[0])


if __name__ == '__main__':
    unittest.main()
