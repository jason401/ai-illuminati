"""Reports over accounts: totals per month and per category, and a text summary."""
from .money import format_amount


def month_of(day):
    """YYYY-MM of a YYYY-MM-DD day."""
    return day[:10]


def monthly_totals(account):
    """Totals per month, in month order: {"2026-01": 12.5, ...}."""
    totals = {}
    for entry in account.entries:
        key = month_of(entry.day)
        totals[key] = round(totals.get(key, 0) + entry.amount, 2)
    return dict(sorted(totals.items()))


def category_totals(account, month=None):
    """Totals per category, for one month when given."""
    totals = {}
    for entry in account.entries:
        if month and month_of(entry.day) != month:
            continue
        totals[entry.category or "other"] = round(totals.get(entry.category or "other", 0) + entry.amount, 2)
    return dict(sorted(totals.items(), key=lambda item: item[1]))


def top_spending(account, count=3):
    """The categories that took the most money (most negative first)."""
    spent = {c: v for c, v in category_totals(account).items() if v < 0}
    return sorted(spent, key=lambda c: spent[c])[:count]


def summary(account, code="USD"):
    """Lines like '2026-01: -$120.00' for each month, then the balance."""
    lines = [f"{month}: {format_amount(value, code)}" for month, value in monthly_totals(account).items()]
    lines.append(f"balance: {format_amount(account.balance(), code)}")
    return "\n".join(lines)


def average_month(account):
    """The mean of the monthly totals (0 when there are none)."""
    totals = list(monthly_totals(account).values())
    return round(sum(totals) / len(totals), 2) if totals else 0
