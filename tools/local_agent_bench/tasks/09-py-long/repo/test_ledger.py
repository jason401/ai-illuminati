import unittest

from ledger.accounts import Account
from ledger.importer import import_statement
from ledger.money import parse_amount, format_amount
from ledger.report import monthly_totals, summary

STATEMENT = """day,memo,amount
2026-01-03,Market,(54.20)
2026-01-15,Payroll,"2,500.00"
2026-01-20,Caltrain,(9.75)
2026-02-02,Rent,"(1,800.00)"
2026-02-14,Flowers,(35.00)
2026-02-27,Payroll,"2,500.00"
"""


class LedgerTest(unittest.TestCase):
    def test_parse_amount(self):
        self.assertEqual(parse_amount("1,234.50"), 1234.5)
        self.assertEqual(parse_amount("(12.00)"), -12.0)
        self.assertEqual(parse_amount("$5"), 5.0)
        self.assertEqual(parse_amount("-3.25"), -3.25)

    def test_format_amount(self):
        self.assertEqual(format_amount(1234.5), "$1,234.50")
        self.assertEqual(format_amount(-3), "-$3.00")

    def test_import_books_every_line(self):
        account = Account("checking")
        self.assertEqual(import_statement(account, STATEMENT), 6)
        self.assertEqual(len(account.entries), 6)
        self.assertEqual(account.balance(), 3101.05)

    def test_monthly_totals(self):
        account = Account("checking")
        import_statement(account, STATEMENT)
        self.assertEqual(monthly_totals(account), {"2026-01": 2436.05, "2026-02": 665.0})

    def test_summary(self):
        account = Account("checking")
        import_statement(account, STATEMENT)
        self.assertEqual(summary(account), "2026-01: $2,436.05\n2026-02: $665.00\nbalance: $3,101.05")


if __name__ == "__main__":
    unittest.main()
