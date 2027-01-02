"""Guard the ring, hover and keyboard shortcut around the picture interaction tested in screens_idle.swift.
The brief reply-jump highlight is a separate background that the chat clears by itself (ChatFind.locate)."""
import pathlib, re, unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCE = (ROOT / 'app/modules/AIChat/ReplyViews.swift').read_text()


class ReplyFocusRing(unittest.TestCase):
    def test_focusable_answer_hides_the_ring(self):
        self.assertIn('.focusable().quietFocus().focused($focused)', SOURCE)
        self.assertRegex(SOURCE, r'func quietFocus\(\)[^}]*focusEffectDisabled\(\)')

    def test_no_bare_focusable_left(self):
        self.assertEqual(re.findall(r'\.focusable\(\)(?!\.quietFocus)', SOURCE), [])

    def test_picture_clears_both_swiftui_focus_targets_and_stale_hover(self):
        button, answer = SOURCE.split('struct ReplyButton:')[1].split('struct Replyable:')
        for view in (button, answer):
            self.assertRegex(view, r'(?s)\.onReceive\(ReplyFocus\.cleared\).*?action\.source\.room == room.*?focused = false')
        self.assertIn('hover.inside = false', answer.split('.contextMenu')[0])

    def test_intentionally_focused_answer_keeps_reply_shortcut(self):
        shortcut = SOURCE.split('if focused || hover.inside {')[1].split('.opacity')[0]
        self.assertIn('.keyboardShortcut("r", modifiers: [.command, .shift])', shortcut)

    def test_reply_jump_highlight_still_clears(self):
        find = (ROOT / 'app/modules/AIChat/ChatFind.swift').read_text()
        self.assertIn('navigation.replyTarget = nil', find.split('func locate')[1].split('func chooseReply')[0])


if __name__ == '__main__':
    unittest.main()
