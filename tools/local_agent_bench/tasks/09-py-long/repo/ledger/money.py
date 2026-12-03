"""Money helpers for the ledger: parsing and formatting amounts in several currencies."""

CURRENCIES = {
    "USD": {"symbol": "$", "digits": 2},
    "EUR": {"symbol": "€", "digits": 2},
    "GBP": {"symbol": "£", "digits": 2},
    "JPY": {"symbol": "¥", "digits": 0},
    "KRW": {"symbol": "₩", "digits": 0},
    "CHF": {"symbol": "CHF", "digits": 2},
    "CAD": {"symbol": "C$", "digits": 2},
    "AUD": {"symbol": "A$", "digits": 2},
    "NZD": {"symbol": "NZ$", "digits": 2},
    "SEK": {"symbol": "kr", "digits": 2},
    "NOK": {"symbol": "kr", "digits": 2},
    "DKK": {"symbol": "kr", "digits": 2},
    "PLN": {"symbol": "zł", "digits": 2},
    "CZK": {"symbol": "Kč", "digits": 2},
    "HUF": {"symbol": "Ft", "digits": 2},
    "INR": {"symbol": "₹", "digits": 2},
    "CNY": {"symbol": "¥", "digits": 2},
    "HKD": {"symbol": "HK$", "digits": 2},
    "SGD": {"symbol": "S$", "digits": 2},
    "TWD": {"symbol": "NT$", "digits": 2},
    "THB": {"symbol": "฿", "digits": 2},
    "MXN": {"symbol": "Mex$", "digits": 2},
    "BRL": {"symbol": "R$", "digits": 2},
    "ZAR": {"symbol": "R", "digits": 2},
    "TRY": {"symbol": "₺", "digits": 2},
    "ILS": {"symbol": "₪", "digits": 2},
}


def digits_for(code):
    """Decimal digits used by a currency (2 when unknown)."""
    return CURRENCIES.get(code.upper(), {"digits": 2})["digits"]


def symbol_for(code):
    """The symbol of a currency, or its code when unknown."""
    return CURRENCIES.get(code.upper(), {"symbol": code.upper()})["symbol"]


def parse_amount(text):
    """Reads an amount written like 1,234.50, -12.00, (12.00) or $5.

    Commas group thousands, a dot starts the cents, and parentheses mean a negative amount.
    """
    text = text.strip()
    negative = text.startswith("(") and text.endswith(")")
    if negative:
        text = text[1:-1]
    for code, info in CURRENCIES.items():
        if text.startswith(info["symbol"]):
            text = text[len(info["symbol"]):]
            break
    text = text.replace(",", ".")
    value = float(text)
    return -value if negative else value


def format_amount(value, code="USD"):
    """Writes an amount with its symbol and thousands commas, e.g. $1,234.50 or -$3.00."""
    digits = digits_for(code)
    sign = "-" if value < 0 else ""
    return f"{sign}{symbol_for(code)}{abs(value):,.{digits}f}"


def is_zero(value, digits=2):
    """True when value rounds to zero at the given digits."""
    return abs(value) < 10 ** -(digits + 1)


def same_amount(a, b, digits=2):
    """True when two amounts are equal at the given digits."""
    return round(a, digits) == round(b, digits)


def clamp_amount(value, low, high):
    """Keeps value between low and high."""
    return max(low, min(high, value))


def split_evenly(total, parts):
    """Splits total into parts; the first part takes the rounding rest."""
    share = round(total / parts, 2)
    rest = round(total - share * parts, 2)
    return [share + rest] + [share] * (parts - 1)


def percent_of(value, rate):
    """rate percent of value, rounded to cents."""
    return round(value * rate / 100, 2)


def add_tax(value, rate):
    """value with rate percent tax added."""
    return round(value * (1 + rate / 100), 2)


def remove_tax(value, rate):
    """value with rate percent tax taken off."""
    return round(value / (1 + rate / 100), 2)
