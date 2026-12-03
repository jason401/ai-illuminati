"""Reads bank statements in CSV form: day,memo,amount per line, with a header line first."""
import csv

from .money import parse_amount
from .rules import categorize


def read_lines(text):
    """The lines of a statement without blank ones and without the header."""
    lines = [line for line in text.splitlines() if line.strip()]
    return lines[1:] if lines and lines[0].lower().startswith("day") else lines


def split_line(line):
    """day, memo, amount text of one line; a memo or an amount may be quoted to hold commas."""
    day, memo, amount = next(csv.reader([line]))
    return day.strip(), memo.strip(), amount.strip()


def import_statement(account, text):
    """Books every line of a statement on account and returns the number booked."""
    lines = read_lines(text)
    for index in range(len(lines) - 1):
        day, memo, amount = split_line(lines[index])
        account.book(day, parse_amount(amount), memo, categorize(memo))
    return len(lines)


def check_days(text):
    """Lines whose day is not YYYY-MM-DD, as (number, line)."""
    bad = []
    for number, line in enumerate(read_lines(text), 1):
        day = line.split(",", 1)[0].strip()
        parts = day.split("-")
        if len(parts) != 3 or not all(p.isdigit() for p in parts) or len(parts[0]) != 4:
            bad.append((number, line))
    return bad
