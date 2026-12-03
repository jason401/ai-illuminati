"""Accounts of the ledger: a name, a kind and the entries booked on it."""
from dataclasses import dataclass, field

KINDS = ("asset", "liability", "income", "expense", "equity")


@dataclass
class Entry:
    day: str          # YYYY-MM-DD
    amount: float     # positive adds to the account, negative takes away
    memo: str = ""
    category: str = ""


@dataclass
class Account:
    name: str
    kind: str = "asset"
    entries: list = field(default_factory=list)

    def __post_init__(self):
        if self.kind not in KINDS:
            raise ValueError(f"unknown account kind: {self.kind}")

    def book(self, day, amount, memo="", category=""):
        """Adds one entry and returns it."""
        entry = Entry(day, amount, memo, category)
        self.entries.append(entry)
        return entry

    def balance(self):
        """The sum of all entries."""
        return round(sum(e.amount for e in self.entries), 2)

    def balance_on(self, day):
        """The sum of the entries up to and including day."""
        return round(sum(e.amount for e in self.entries if e.day <= day), 2)

    def between(self, first, last):
        """Entries from first to last, both included."""
        return [e for e in self.entries if first <= e.day <= last]

    def largest(self, count=3):
        """The entries with the largest amounts, biggest first."""
        return sorted(self.entries, key=lambda e: e.amount, reverse=True)[:count]

    def smallest(self, count=3):
        """The entries with the smallest amounts, smallest first."""
        return sorted(self.entries, key=lambda e: e.amount)[:count]

    def by_category(self):
        """Totals per category; entries without one are under ''."""
        totals = {}
        for e in self.entries:
            totals[e.category] = round(totals.get(e.category, 0) + e.amount, 2)
        return totals

    def memos(self, word):
        """Entries whose memo has word in it, any case."""
        return [e for e in self.entries if word.lower() in e.memo.lower()]

    def days(self):
        """The days that have entries, in order, each once."""
        return sorted({e.day for e in self.entries})

    def remove(self, entry):
        """Takes one entry out; False when it is not there."""
        if entry in self.entries:
            self.entries.remove(entry)
            return True
        return False

    def copy(self, name=None):
        """A new account with the same kind and copies of the entries."""
        return Account(name or self.name, self.kind, [Entry(e.day, e.amount, e.memo, e.category) for e in self.entries])


class Book:
    """All accounts by name."""

    def __init__(self):
        self.accounts = {}

    def open(self, name, kind="asset"):
        if name in self.accounts:
            raise ValueError(f"account exists: {name}")
        self.accounts[name] = Account(name, kind)
        return self.accounts[name]

    def get(self, name):
        return self.accounts[name]

    def close(self, name):
        account = self.accounts.pop(name)
        if account.balance() != 0:
            self.accounts[name] = account
            raise ValueError(f"account {name} still holds {account.balance()}")

    def transfer(self, day, source, target, amount, memo=""):
        """Moves amount from source to target as two entries."""
        self.get(source).book(day, -amount, memo)
        self.get(target).book(day, amount, memo)

    def total(self, kind=None):
        return round(sum(a.balance() for a in self.accounts.values() if kind is None or a.kind == kind), 2)

    def names(self, kind=None):
        return sorted(n for n, a in self.accounts.items() if kind is None or a.kind == kind)
